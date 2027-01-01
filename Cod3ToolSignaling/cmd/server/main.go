// Command server is the Cod3Tool signaling + relay server.
//
// It listens on a single port (default 18443) and serves:
//
//	/ws    WebSocket signaling endpoint (JSON messages)
//	/relay WebSocket binary relay endpoint (raw bytes bridge)
//
// The server supports Proxy Protocol v2 (from Taiwan FRP) to extract the
// real client IP for rate limiting.
package main

import (
	"crypto/tls"
	"encoding/binary"
	"encoding/json"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/gorilla/websocket"

	"cod3tool/signaling/internal/certpin"
	"cod3tool/signaling/internal/limit"
	"cod3tool/signaling/internal/protocol"
	"cod3tool/signaling/internal/store"
)

// ---------------------------------------------------------------------------
// Proxy Protocol v2
// ---------------------------------------------------------------------------

// ppv2Conn wraps a net.Conn that has already had its Proxy Protocol v2 header
// consumed. If the first 16 bytes were not a PPv2 header, they are buffered
// in buf and replayed on the first Read.
type ppv2Conn struct {
	net.Conn
	buf []byte
	ip  string // real client IP extracted from PPv2, empty if not PPv2
}

func (c *ppv2Conn) Read(b []byte) (int, error) {
	if len(c.buf) > 0 {
		n := copy(b, c.buf)
		c.buf = c.buf[n:]
		return n, nil
	}
	return c.Conn.Read(b)
}

// RemoteAddr returns the PPv2-extracted client IP when available, falling
// back to the TCP remote address.
func (c *ppv2Conn) RemoteAddr() net.Addr {
	if c.ip != "" {
		return &net.TCPAddr{IP: net.ParseIP(c.ip)}
	}
	return c.Conn.RemoteAddr()
}

// ppv2Listener wraps a net.Listener and parses the Proxy Protocol v2 header
// from each accepted connection.
type ppv2Listener struct {
	net.Listener
}

func (l *ppv2Listener) Accept() (net.Conn, error) {
	raw, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}

	header := make([]byte, 16)
	if _, err := io.ReadFull(raw, header); err != nil {
		raw.Close()
		return nil, err
	}

	// PPv2 signature: 0x0E 0x15 0x01 0x00
	if header[0] == 0x0E && header[1] == 0x15 && header[2] == 0x01 && header[3] == 0x00 {
		length := int(header[6])<<8 | int(header[7])
		family := header[5] & 0x0F // lower nibble: 1=IPv4, 2=IPv6

		addrBlock := make([]byte, length)
		if _, err := io.ReadFull(raw, addrBlock); err != nil {
			raw.Close()
			return nil, err
		}

		var ip string
		switch family {
		case 1: // IPv4: 4-byte src IP at offset 0
			ip = net.IP(addrBlock[0:4]).String()
		case 2: // IPv6: 16-byte src IP at offset 0
			ip = net.IP(addrBlock[0:16]).String()
		}

		return &ppv2Conn{Conn: raw, ip: ip}, nil
	}

	// Not PPv2: the 16 bytes are the start of the HTTP request; buffer them.
	return &ppv2Conn{Conn: raw, buf: header}, nil
}

// ---------------------------------------------------------------------------
// Connection tracking
// ---------------------------------------------------------------------------

// conn is a single WebSocket signaling connection.
type conn struct {
	id   string
	ws   *websocket.Conn
	kind string // "agent" or "phone"
	ip   string
}

// relayPair holds the two WebSocket connections that share a pairing token.
type relayPair struct {
	token string
	a     *websocket.Conn
	b     *websocket.Conn
}

// pendingPairing tracks a phone that has submitted a pairing code and is
// waiting for the agent's decision.
type pendingPairing struct {
	code    string
	phoneID string
	agentID string
	phone   *conn
}

// Hub is the central state for all live connections and pending pairings.
type Hub struct {
	mu      sync.Mutex
	conns   map[string]*conn          // deviceID -> signaling conn
	relays  map[string]*relayPair     // token -> relay pair
	pending map[string]*pendingPairing // code -> pending pairing
	store   *store.Store
	limiter *limit.Limiter
}

func newHub(st *store.Store, lim *limit.Limiter) *Hub {
	return &Hub{
		conns:   map[string]*conn{},
		relays:  map[string]*relayPair{},
		pending: map[string]*pendingPairing{},
		store:   st,
		limiter: lim,
	}
}

func (h *Hub) addConn(c *conn) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.conns[c.id] = c
}

func (h *Hub) removeConn(id string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.conns, id)
}

func (h *Hub) getConn(id string) *conn {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.conns[id]
}

func (h *Hub) sendJSON(c *conn, msg *protocol.Message) {
	_ = c.ws.WriteJSON(msg)
}

// notifyStatus sends a status message to every connected phone that has the
// device in its per-phone roster.
func (h *Hub) notifyStatus(deviceID string, online bool) {
	d := h.store.Device(deviceID)
	if d == nil {
		return
	}
	msg := &protocol.Message{
		Type:     protocol.KindStatus,
		DeviceID: deviceID,
		Payload: protocol.Payload{
			Status: &protocol.Status{
				ComputerDeviceID: deviceID,
				Online:           online,
				Name:             d.Name,
			},
		},
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, c := range h.conns {
		if c.kind == "phone" && h.store.PairingExists(c.id, deviceID) {
			_ = c.ws.WriteJSON(msg)
		}
	}
}

// buildRoster returns the per-phone roster payload: every computer paired
// with phoneID, with its current online state.
func (h *Hub) buildRoster(phoneID string) protocol.Payload {
	agentIDs := h.store.ListPairingsForPhone(phoneID)
	info := make([]protocol.ComputerInfo, 0, len(agentIDs))
	for _, agentID := range agentIDs {
		name := agentID
		online := false
		protoVer := 0
		if d := h.store.Device(agentID); d != nil {
			name = d.Name
			online = d.Online
			protoVer = d.ProtocolVersion
		}
		info = append(info, protocol.ComputerInfo{DeviceID: agentID, Name: name, Online: online, ProtocolVersion: protoVer})
	}
	return protocol.Payload{Computers: &protocol.ComputersPayload{Computers: info}}
}

// sendRoster pushes the per-phone roster to one phone connection.
func (h *Hub) sendRoster(c *conn) {
	h.sendJSON(c, &protocol.Message{Type: protocol.KindComputers, DeviceID: c.id, Payload: h.buildRoster(c.id)})
}

// refreshRostersForAgent re-sends the roster to every connected phone that
// has the given agent in its roster. Called on register / online-offline /
// unbind so list views stay current.
func (h *Hub) refreshRostersForAgent(agentID string) {
	phones := h.store.PhonesPairedWith(agentID)
	h.mu.Lock()
	var targets []*conn
	for _, phoneID := range phones {
		if c, ok := h.conns[phoneID]; ok && c.kind == "phone" {
			targets = append(targets, c)
		}
	}
	h.mu.Unlock()
	for _, c := range targets {
		h.sendRoster(c)
	}
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

var upgrader = websocket.Upgrader{
	ReadBufferSize:  4096,
	WriteBufferSize: 4096,
}

// sendError sends an error message over a WebSocket.
func sendError(ws *websocket.Conn, code int, msg string) {
	_ = ws.WriteJSON(&protocol.Message{
		Type: protocol.KindError,
		Payload: protocol.Payload{
			Error: &protocol.ErrorPayload{Code: code, Message: msg},
		},
	})
}

// closeWithCode sends a WebSocket close frame with the given code and reason.
func closeWithCode(ws *websocket.Conn, code int, reason string) {
	payload := make([]byte, 2+len(reason))
	binary.BigEndian.PutUint16(payload, uint16(code))
	copy(payload[2:], reason)
	_ = ws.WriteControl(websocket.CloseMessage, payload, time.Now().Add(time.Second))
}

// extractIP pulls the IP out of r.RemoteAddr (host:port).
func extractIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// ---------------------------------------------------------------------------
// /ws signaling handler
// ---------------------------------------------------------------------------

func (h *Hub) handleWS(w http.ResponseWriter, r *http.Request) {
	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("ws upgrade: %v", err)
		return
	}
	defer ws.Close()

	ip := extractIP(r)

	// The first message must be register (agent) or pairingRequest (phone).
	ws.SetReadDeadline(time.Now().Add(10 * time.Second))
	_, data, err := ws.ReadMessage()
	if err != nil {
		return
	}

	var msg protocol.Message
	if err := json.Unmarshal(data, &msg); err != nil {
		sendError(ws, 4000, "invalid JSON")
		return
	}

	var c *conn

	switch msg.Type {
	case protocol.KindRegister:
		reg := msg.Payload.Register
		if reg == nil {
			sendError(ws, 4000, "missing register payload")
			return
		}
		deviceID := msg.DeviceID
		h.store.Register(deviceID, reg.Name, reg.OS, reg.Version, reg.ProtocolVersion)
		h.store.SetHostKey(deviceID, reg.HostKey)
		c = &conn{id: deviceID, ws: ws, kind: "agent", ip: ip}
		h.addConn(c)

		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindRegisterAck,
			DeviceID: deviceID,
			Payload:  protocol.Payload{RegisterAck: &protocol.RegisterAck{DeviceID: deviceID}},
		})
		h.notifyStatus(deviceID, true)
		h.refreshRostersForAgent(deviceID)

	case protocol.KindPhoneHello:
		ph := msg.Payload.PhoneHello
		if ph == nil || ph.PhoneID == "" {
			sendError(ws, 4000, "missing phoneHello payload")
			return
		}
		c = &conn{id: ph.PhoneID, ws: ws, kind: "phone", ip: ip}
		h.addConn(c)
		h.sendRoster(c)

	case protocol.KindUnbind:
		ub := msg.Payload.Unbind
		if ub == nil || ub.PhoneID == "" || ub.ComputerDeviceID == "" {
			sendError(ws, 4000, "missing unbind payload")
			return
		}
		c = &conn{id: ub.PhoneID, ws: ws, kind: "phone", ip: ip}
		h.addConn(c)
		h.handleUnbind(c, ub)
		h.sendRoster(c)

	case protocol.KindPairingRequest:
		pr := msg.Payload.PairingRequest
		if pr == nil {
			sendError(ws, 4000, "missing pairingRequest payload")
			return
		}
		c = &conn{id: msg.DeviceID, ws: ws, kind: "phone", ip: ip}
		h.addConn(c)
		h.sendRoster(c)
		h.handlePairingRequest(c, pr, ip)

	default:
		sendError(ws, 4000, "first message must be register, phoneHello, unbind, or pairingRequest")
		return
	}

	// Steady-state read loop.
	ws.SetReadDeadline(time.Time{})
	for {
		_, data, err := ws.ReadMessage()
		if err != nil {
			break
		}
		var msg protocol.Message
		if err := json.Unmarshal(data, &msg); err != nil {
			continue
		}
		switch msg.Type {
		case protocol.KindHeartbeat:
			h.sendJSON(c, &protocol.Message{
				Type:     protocol.KindHeartbeatAck,
				DeviceID: c.id,
			})
		case protocol.KindPairingCode:
			h.handlePairingCode(c, msg)
		case protocol.KindPairingDecision:
			h.handlePairingDecision(c, msg)
		case protocol.KindUnbind:
			if msg.Payload.Unbind != nil && c.kind == "phone" {
				h.handleUnbind(c, msg.Payload.Unbind)
				h.sendRoster(c)
			}
		case protocol.KindDisconnect:
			return
		}
	}

	// Cleanup on disconnect.
	h.removeConn(c.id)
	if c.kind == "agent" {
		h.store.SetOnline(c.id, false)
		h.notifyStatus(c.id, false)
		h.refreshRostersForAgent(c.id)
	}
	if c.kind == "phone" {
		h.mu.Lock()
		for code, pp := range h.pending {
			if pp.phone == c {
				delete(h.pending, code)
			}
		}
		h.mu.Unlock()
	}
}

// handleUnbind removes a phone's pairing with a computer: deletes the token
// and roster entry, acks the phone, notifies the agent, and refreshes the
// rosters of all phones that had that computer.
func (h *Hub) handleUnbind(c *conn, ub *protocol.Unbind) {
	removed := h.store.RemovePairing(ub.PhoneID, ub.ComputerDeviceID)
	if !removed {
		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindUnbindAck,
			DeviceID: c.id,
			Payload: protocol.Payload{UnbindAck: &protocol.UnbindAck{
				OK:               false,
				ComputerDeviceID: ub.ComputerDeviceID,
				Reason:           "not paired",
			}},
		})
		return
	}

	h.sendJSON(c, &protocol.Message{
		Type:     protocol.KindUnbindAck,
		DeviceID: c.id,
		Payload: protocol.Payload{UnbindAck: &protocol.UnbindAck{
			OK:               true,
			ComputerDeviceID: ub.ComputerDeviceID,
		}},
	})

	// Notify the agent so it drops the phone from its local device list.
	if agentConn := h.getConn(ub.ComputerDeviceID); agentConn != nil {
		h.sendJSON(agentConn, &protocol.Message{
			Type:     protocol.KindUnbindNotification,
			DeviceID: ub.ComputerDeviceID,
			Payload: protocol.Payload{UnbindNotification: &protocol.UnbindNotification{
				PhoneID:          ub.PhoneID,
				ComputerDeviceID: ub.ComputerDeviceID,
			}},
		})
	}

	h.refreshRostersForAgent(ub.ComputerDeviceID)
}

// handlePairingCode stores a new pairing code offered by an agent.
func (h *Hub) handlePairingCode(c *conn, msg protocol.Message) {
	pc := msg.Payload.PairingCode
	if pc == nil {
		return
	}
	ttl := time.Duration(pc.TTLSeconds) * time.Second
	if ttl <= 0 {
		ttl = 5 * time.Minute
	}
	h.store.OfferCode(pc.Code, c.id, ttl)
}

// handlePairingRequest processes a phone's pairing attempt.
func (h *Hub) handlePairingRequest(c *conn, pr *protocol.PairingRequest, ip string) {
	// 1. Look up the code.
	pc := h.store.LookupCode(pr.Code)
	if pc == nil {
		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindPairingResponse,
			DeviceID: c.id,
			Payload:  protocol.Payload{PairingResponse: &protocol.PairingResponse{OK: false, Reason: "code not found or expired"}},
		})
		return
	}

	// 2. Rate-limit by real client IP (per todo: 5 wrong guesses invalidate).
	if !h.limiter.Allow(ip, 5) || pc.Attempts > 5 {
		h.store.InvalidateCode(pr.Code)
		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindPairingResponse,
			DeviceID: c.id,
			Payload:  protocol.Payload{PairingResponse: &protocol.PairingResponse{OK: false, Reason: "too many attempts"}},
		})
		return
	}

	// 3. Record the pending pairing so the decision handler can find the phone.
	h.mu.Lock()
	h.pending[pr.Code] = &pendingPairing{
		code:    pr.Code,
		phoneID: pr.PhoneID,
		agentID: pc.AgentID,
		phone:   c,
	}
	h.mu.Unlock()

	// 4. Notify the agent that a phone is requesting this code.
	agentConn := h.getConn(pc.AgentID)
	if agentConn != nil {
		h.sendJSON(agentConn, &protocol.Message{
			Type:     protocol.KindPairingStatus,
			DeviceID: pc.AgentID,
			Payload:  protocol.Payload{PairingStatus: &protocol.PairingStatus{
				Code:                 pr.Code,
				PhoneID:              pr.PhoneID,
				Action:               protocol.ActionRequested,
				PhoneProtocolVersion: pr.ProtocolVersion,
			}},
		})
	}
	// The phone stays connected and waits in the read loop for the pairingResponse.
}

// handlePairingDecision processes the agent's approve/reject decision.
func (h *Hub) handlePairingDecision(c *conn, msg protocol.Message) {
	pd := msg.Payload.PairingDecision
	if pd == nil {
		return
	}

	h.mu.Lock()
	pp, ok := h.pending[pd.Code]
	if ok {
		delete(h.pending, pd.Code)
	}
	h.mu.Unlock()

	if !ok {
		return
	}

	switch pd.Action {
	case protocol.ActionApproved:
		// Pairings are long-lived: the token only expires after 10 years.
		// The phone's per-phone roster (persisted) is the source of truth
		// for "which computers this phone can connect to".
		tok := h.store.IssueToken(pp.phoneID, pp.agentID, 10*365*24*time.Hour)
		h.store.InvalidateCode(pd.Code) // one-time code: consume it on success

		// Tell the agent the pairing succeeded.
		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindPairingStatus,
			DeviceID: c.id,
			Payload:  protocol.Payload{PairingStatus: &protocol.PairingStatus{
				Code:         pd.Code,
				PhoneID:      pp.phoneID,
				Action:       protocol.ActionApproved,
				PairingToken: tok,
			}},
		})

		// Tell the phone the pairing succeeded.
		h.sendJSON(pp.phone, &protocol.Message{
			Type:     protocol.KindPairingResponse,
			DeviceID: pp.phoneID,
			Payload:  protocol.Payload{PairingResponse: &protocol.PairingResponse{
				OK:                   true,
				PairingToken:         tok,
				ComputerDeviceID:     pp.agentID,
				AgentProtocolVersion: pd.AgentProtocolVersion,
			}},
		})

		// The new computer now appears in every phone's roster that has it.
		h.sendRoster(pp.phone)
		h.refreshRostersForAgent(pp.agentID)

	case protocol.ActionRejected:
		h.store.InvalidateCode(pd.Code)

		// Tell the agent the pairing was rejected.
		h.sendJSON(c, &protocol.Message{
			Type:     protocol.KindPairingStatus,
			DeviceID: c.id,
			Payload:  protocol.Payload{PairingStatus: &protocol.PairingStatus{
				Code:    pd.Code,
				PhoneID: pp.phoneID,
				Action:  protocol.ActionRejected,
			}},
		})

		// Tell the phone the pairing was rejected. When the agent provided
		// a human-readable (Chinese) reason — e.g. "手機端太舊，請更新 App"
		// — forward it instead of the generic "rejected".
		reason := pd.Reason
		if reason == "" {
			reason = "rejected"
		}
		h.sendJSON(pp.phone, &protocol.Message{
			Type:     protocol.KindPairingResponse,
			DeviceID: pp.phoneID,
			Payload:  protocol.Payload{PairingResponse: &protocol.PairingResponse{
				OK:     false,
				Reason: reason,
			}},
		})
	}
}

// ---------------------------------------------------------------------------
// /relay handler
// ---------------------------------------------------------------------------

func (h *Hub) handleRelay(w http.ResponseWriter, r *http.Request) {
	token := r.URL.Query().Get("token")
	if token == "" {
		http.Error(w, "missing token", http.StatusBadRequest)
		return
	}

	// Validate the token.
	pt := h.store.LookupToken(token)
	if pt == nil {
		ws, err := upgrader.Upgrade(w, r, nil)
		if err == nil {
			closeWithCode(ws, 4001, "invalid or expired token")
			ws.Close()
		}
		return
	}

	// The agent must be online (has an active /ws connection).
	if h.getConn(pt.AgentID) == nil {
		ws, err := upgrader.Upgrade(w, r, nil)
		if err == nil {
			closeWithCode(ws, 4002, "agent not connected")
			ws.Close()
		}
		return
	}

	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("relay upgrade: %v", err)
		return
	}
	defer ws.Close()

	// Register this side in the relay pair.
	h.mu.Lock()
	pair, exists := h.relays[token]
	if !exists {
		pair = &relayPair{token: token}
		h.relays[token] = pair
	}

	if pair.a == nil {
		pair.a = ws
	} else {
		pair.b = ws
	}
	h.mu.Unlock()

	h.store.SetRelayOpen(token, true)

	// Each side runs its own read loop for the lifetime of the connection.
	// It reads from its ws and forwards to the peer (if connected).
	// If the peer is not connected yet, messages are discarded (the SSH
	// handshake has not started, so no data should be flowing).
	for {
		mt, data, err := ws.ReadMessage()
		if err != nil {
			break
		}

		h.mu.Lock()
		var target *websocket.Conn
		if pair.a == ws {
			target = pair.b
		} else {
			target = pair.a
		}
		h.mu.Unlock()

		if target != nil {
			if err := target.WriteMessage(mt, data); err != nil {
				break
			}
		}
	}

	// Cleanup: remove this side and close the peer if it is still here.
	h.mu.Lock()
	var other *websocket.Conn
	if pair.a == ws {
		pair.a = nil
		other = pair.b
	} else {
		pair.b = nil
		other = pair.a
	}
	if pair.a == nil && pair.b == nil {
		delete(h.relays, token)
	}
	h.mu.Unlock()

	h.store.SetRelayOpen(token, false)

	if other != nil {
		closeWithCode(other, 1000, "peer disconnected")
		other.Close()
	}
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------

func main() {
	port := flag.String("port", "18443", "listen port")
	certFile := flag.String("cert", "", "TLS certificate file (empty = self-signed, see -self-signed)")
	keyFile := flag.String("key", "", "TLS key file (empty = self-signed, see -self-signed)")
	selfSigned := flag.Bool("self-signed", true,
		"generate/load a self-signed cert in the data dir when -cert/-key are empty; "+
			"the phone pins its fingerprint from the pairing QR code (DECISIONS section 19). "+
			"Set false only for local plaintext testing")
	dataDir := flag.String("data", "data", "data directory for devices.json")
	flag.Parse()

	dataPath := filepath.Join(*dataDir, "devices.json")

	st, err := store.New(dataPath)
	if err != nil {
		log.Fatalf("store: %v", err)
	}

	lim := limit.New(5 * time.Minute)
	hub := newHub(st, lim)

	// Background save every 30 seconds.
	saveDone := make(chan struct{})
	go func() {
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				if err := st.Save(); err != nil {
					log.Printf("periodic save: %v", err)
				}
			case <-saveDone:
				return
			}
		}
	}()

	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.handleWS)
	mux.HandleFunc("/relay", hub.handleRelay)

	ln, err := net.Listen("tcp", ":"+*port)
	if err != nil {
		log.Fatalf("listen: %v", err)
	}
	ln = &ppv2Listener{Listener: ln}

	srv := &http.Server{Handler: mux}

	// Graceful shutdown on SIGINT / SIGTERM.
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)

	go func() {
		<-sigCh
		log.Println("shutting down…")
		close(saveDone)
		if err := st.Save(); err != nil {
			log.Printf("final save: %v", err)
		}
		srv.Close()
	}()

	if *certFile != "" && *keyFile != "" {
		log.Printf("listening on :%s (TLS)", *port)
		if err := srv.ServeTLS(ln, *certFile, *keyFile); err != nil && err != http.ErrServerClosed {
			log.Fatalf("serve: %v", err)
		}
	} else if *selfSigned {
		cert, fingerprint, err := certpin.LoadOrGenerate(*dataDir)
		if err != nil {
			log.Fatalf("self-signed cert: %v", err)
		}
		srv.TLSConfig = &tls.Config{
			Certificates: []tls.Certificate{cert},
			MinVersion:   tls.VersionTLS12,
		}
		log.Printf("listening on :%s (TLS self-signed, cert fingerprint fp=%s)", *port, fingerprint)
		if err := srv.ServeTLS(ln, "", ""); err != nil && err != http.ErrServerClosed {
			log.Fatalf("serve: %v", err)
		}
	} else {
		log.Printf("listening on :%s (no TLS)", *port)
		if err := srv.Serve(ln); err != nil && err != http.ErrServerClosed {
			log.Fatalf("serve: %v", err)
		}
	}
}
