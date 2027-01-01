// Package certpin generates and loads the signaling server's self-signed
// TLS certificate (DECISIONS.md section 19, decided 2027-01-02).
//
// The Taiwan FRP domain cannot get a publicly trusted certificate, so the
// server presents a self-signed one and the phone pins exactly this
// certificate: its SHA-256 fingerprint (base64url, no padding) travels in
// the pairing QR code (fp=...), shown by the desktop agent after it
// observes the certificate on its own signaling connection.
package certpin

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"time"
)

// DNSNames are the names the certificate is issued for. The phone does
// not rely on name validation (it pins the fingerprint), but keeping the
// FRP name correct avoids confusion in logs and manual checks.
var DNSNames = []string{"chung-cht1.taiwanfrp.me", "localhost"}

// Fingerprint returns the base64url (no padding) SHA-256 of a DER cert —
// the exact string the pairing QR code carries as fp=.
func Fingerprint(der []byte) string {
	sum := sha256.Sum256(der)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

// LoadOrGenerate loads cert.pem/key.pem from dir, generating a fresh
// self-signed ECDSA P-256 pair (10-year validity; rotation = delete the
// files and re-pair, which re-pins via a new QR code) when absent.
// Returns the TLS certificate and its QR fingerprint.
func LoadOrGenerate(dir string) (tls.Certificate, string, error) {
	certPath := filepath.Join(dir, "cert.pem")
	keyPath := filepath.Join(dir, "key.pem")
	if certPEM, err := os.ReadFile(certPath); err == nil {
		if keyPEM, err := os.ReadFile(keyPath); err == nil {
			cert, err := tls.X509KeyPair(certPEM, keyPEM)
			if err != nil {
				return tls.Certificate{}, "", fmt.Errorf("load existing cert: %w", err)
			}
			return cert, Fingerprint(cert.Certificate[0]), nil
		}
	}
	certPEM, keyPEM, err := Generate()
	if err != nil {
		return tls.Certificate{}, "", err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return tls.Certificate{}, "", err
	}
	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		return tls.Certificate{}, "", err
	}
	if err := os.WriteFile(keyPath, keyPEM, 0o600); err != nil {
		return tls.Certificate{}, "", err
	}
	cert, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	return cert, Fingerprint(cert.Certificate[0]), nil
}

// Generate creates a new self-signed certificate/key PEM pair.
func Generate() (certPEM, keyPEM []byte, err error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return nil, nil, err
	}
	tmpl := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: DNSNames[0], Organization: []string{"Cod3Tool"}},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().AddDate(10, 0, 0),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     DNSNames,
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return nil, nil, err
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, nil, err
	}
	certPEM = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM = pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})
	return certPEM, keyPEM, nil
}
