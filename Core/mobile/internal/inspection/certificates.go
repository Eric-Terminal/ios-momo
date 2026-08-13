package inspection

import (
	"container/list"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"math/big"
	"net"
	"sync"
	"time"
)

const maximumCachedCertificates = 64

type certificateCacheEntry struct {
	host        string
	certificate *tls.Certificate
}

type certificateAuthority struct {
	certificate *x509.Certificate
	privateKey  *ecdsa.PrivateKey
	leafKey     *ecdsa.PrivateKey
	mutex       sync.Mutex
	entries     map[string]*list.Element
	order       *list.List
}

func newCertificateAuthority(
	certificate *x509.Certificate,
	privateKey *ecdsa.PrivateKey,
) (*certificateAuthority, error) {
	leafKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	return &certificateAuthority{
		certificate: certificate,
		privateKey:  privateKey,
		leafKey:     leafKey,
		entries:     make(map[string]*list.Element),
		order:       list.New(),
	}, nil
}

func (a *certificateAuthority) certificateFor(host string) (*tls.Certificate, error) {
	host = normalizeHost(host)
	a.mutex.Lock()
	defer a.mutex.Unlock()
	if element := a.entries[host]; element != nil {
		a.order.MoveToFront(element)
		return element.Value.(*certificateCacheEntry).certificate, nil
	}

	serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
	serial, err := rand.Int(rand.Reader, serialLimit)
	if err != nil {
		return nil, err
	}
	now := time.Now()
	notAfter := now.Add(7 * 24 * time.Hour)
	if a.certificate.NotAfter.Before(notAfter) {
		notAfter = a.certificate.NotAfter
	}
	template := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: host},
		NotBefore:    now.Add(-5 * time.Minute),
		NotAfter:     notAfter,
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	if ip := net.ParseIP(host); ip != nil {
		template.IPAddresses = []net.IP{ip}
	} else {
		template.DNSNames = []string{host}
	}
	der, err := x509.CreateCertificate(
		rand.Reader,
		template,
		a.certificate,
		&a.leafKey.PublicKey,
		a.privateKey,
	)
	if err != nil {
		return nil, err
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, err
	}
	certificate := &tls.Certificate{
		Certificate: [][]byte{der, a.certificate.Raw},
		PrivateKey:  a.leafKey,
		Leaf:        leaf,
	}
	element := a.order.PushFront(&certificateCacheEntry{host: host, certificate: certificate})
	a.entries[host] = element
	if a.order.Len() > maximumCachedCertificates {
		oldest := a.order.Back()
		delete(a.entries, oldest.Value.(*certificateCacheEntry).host)
		a.order.Remove(oldest)
	}
	return certificate, nil
}

func (a *certificateAuthority) trim() {
	a.mutex.Lock()
	defer a.mutex.Unlock()
	clear(a.entries)
	a.order.Init()
}
