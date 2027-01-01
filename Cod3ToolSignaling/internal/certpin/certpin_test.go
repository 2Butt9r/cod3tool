package certpin

import (
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/pem"
	"testing"
)

func TestGenerateAndFingerprint(t *testing.T) {
	certPEM, keyPEM, err := Generate()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := tls.X509KeyPair(certPEM, keyPEM); err != nil {
		t.Fatal(err)
	}
	block, _ := pem.Decode(certPEM)
	if block == nil {
		t.Fatal("no PEM block")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, name := range cert.DNSNames {
		if name == "chung-cht1.taiwanfrp.me" {
			found = true
		}
	}
	if !found {
		t.Fatalf("DNSNames = %v", cert.DNSNames)
	}
	// Fingerprint is base64url SHA-256 of the DER, 43 chars, no padding.
	sum := sha256.Sum256(block.Bytes)
	want := base64.RawURLEncoding.EncodeToString(sum[:])
	if got := Fingerprint(block.Bytes); got != want || len(got) != 43 {
		t.Fatalf("Fingerprint = %q, want %q", got, want)
	}
}

func TestLoadOrGenerateStable(t *testing.T) {
	dir := t.TempDir()
	_, fp1, err := LoadOrGenerate(dir)
	if err != nil {
		t.Fatal(err)
	}
	_, fp2, err := LoadOrGenerate(dir)
	if err != nil {
		t.Fatal(err)
	}
	if fp1 == "" || fp1 != fp2 {
		t.Fatalf("fingerprints differ: %q vs %q", fp1, fp2)
	}
}
