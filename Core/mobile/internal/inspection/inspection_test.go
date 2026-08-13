package inspection

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"golang.org/x/net/http2"
)

func TestPolicyMatchesOnlyExplicitlyIncludedDomains(t *testing.T) {
	policy := Policy{
		Enabled:         true,
		IncludedDomains: []string{"*.example.com", ".example.org", "*google.com", "api?.example.net"},
		ExcludedDomains: []string{"private.example.com"},
	}
	policy.normalize()

	for _, host := range []string{"api.example.com", "example.org", "www.example.org", "mail.google.com", "api1.example.net"} {
		if !policy.Matches(host) {
			t.Fatalf("预期 %q 命中解密范围", host)
		}
	}
	for _, host := range []string{"example.com", "private.example.com", "api12.example.net", "unrelated.test"} {
		if policy.Matches(host) {
			t.Fatalf("预期 %q 绕过解密", host)
		}
	}
}

func TestTransparentMITMHTTP11CapturesAndRedactsSession(t *testing.T) {
	upstream := newTLSTestServer(t)
	defer upstream.Close()
	engine, roots := newTestEngine(t, upstream)
	defer engine.transport.CloseIdleConnections()

	client, server := net.Pipe()
	metadata := &C.Metadata{
		NetWork: C.TCP,
		Type:    C.TUN,
		DstIP:   netip.MustParseAddr("203.0.113.8"),
		DstPort: 443,
		Host:    "example.com",
	}
	go engine.HandleTCPConn(server, metadata)
	tlsClient := tls.Client(client, &tls.Config{
		RootCAs:    roots,
		ServerName: "example.com",
		NextProtos: []string{"http/1.1"},
		MinVersion: tls.VersionTLS12,
	})
	if err := tlsClient.Handshake(); err != nil {
		t.Fatalf("与本机 MITM 握手失败：%v", err)
	}
	request := "POST /echo?q=1 HTTP/1.1\r\n" +
		"Host: example.com\r\n" +
		"Authorization: Bearer should-not-leak\r\n" +
		"Cookie: session=should-not-leak\r\n" +
		"Content-Length: 5\r\n" +
		"Connection: close\r\n\r\nhello"
	if _, err := io.WriteString(tlsClient, request); err != nil {
		t.Fatalf("发送解密请求失败：%v", err)
	}
	response, err := http.ReadResponse(bufio.NewReader(tlsClient), nil)
	if err != nil {
		t.Fatalf("读取解密响应失败：%v", err)
	}
	body, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatalf("读取响应正文失败：%v", err)
	}
	_ = response.Body.Close()
	_ = tlsClient.Close()
	if string(body) != "received:hello" {
		t.Fatalf("响应正文错误：%q", body)
	}

	session := awaitSession(t, engine)
	if session.StatusCode == nil || *session.StatusCode != http.StatusOK {
		t.Fatalf("会话状态码错误：%v", session.StatusCode)
	}
	if got := headerValue(session.RequestHeaders, "Authorization"); got != "<已隐藏>" {
		t.Fatalf("Authorization 未脱敏：%q", got)
	}
	if got := headerValue(session.RequestHeaders, "Cookie"); got != "<已隐藏>" {
		t.Fatalf("Cookie 未脱敏：%q", got)
	}
	requestBody, err := os.ReadFile(filepath.Join(engine.store.directory, session.RequestBodyFile))
	if err != nil {
		t.Fatalf("读取捕获的请求正文：%v", err)
	}
	if string(requestBody) != "hello" {
		t.Fatalf("请求正文捕获错误：%q", requestBody)
	}
}

func TestTransparentMITMHTTP2(t *testing.T) {
	upstream := newTLSTestServer(t)
	defer upstream.Close()
	engine, roots := newTestEngine(t, upstream)
	defer engine.transport.CloseIdleConnections()

	transport := &http2.Transport{
		TLSClientConfig: &tls.Config{
			RootCAs:    roots,
			ServerName: "example.com",
			NextProtos: []string{"h2"},
			MinVersion: tls.VersionTLS12,
		},
		DialTLSContext: func(ctx context.Context, network, address string, _ *tls.Config) (net.Conn, error) {
			client, server := net.Pipe()
			go engine.HandleTCPConn(server, &C.Metadata{
				NetWork: C.TCP,
				Type:    C.TUN,
				DstIP:   netip.MustParseAddr("203.0.113.8"),
				DstPort: 443,
				Host:    "example.com",
			})
			connection := tls.Client(client, &tls.Config{
				RootCAs:    roots,
				ServerName: "example.com",
				NextProtos: []string{"h2"},
				MinVersion: tls.VersionTLS12,
			})
			return connection, connection.HandshakeContext(ctx)
		},
	}
	client := &http.Client{Transport: transport}
	response, err := client.Get("https://example.com/h2")
	if err != nil {
		t.Fatalf("发送 HTTP/2 请求失败：%v", err)
	}
	body, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatalf("读取 HTTP/2 响应：%v", err)
	}
	_ = response.Body.Close()
	transport.CloseIdleConnections()
	if string(body) != "http2" {
		t.Fatalf("HTTP/2 响应错误：%q", body)
	}
	if session := awaitSession(t, engine); session.Protocol != "HTTP/2.0" {
		t.Fatalf("未记录 HTTP/2 协议：%q", session.Protocol)
	}
}

func TestSessionStoreEnforcesLimitWithinCurrentSegment(t *testing.T) {
	store, err := newSessionStore(t.TempDir(), 1024)
	if err != nil {
		t.Fatalf("创建会话存储：%v", err)
	}
	for index := 0; index < 4; index++ {
		id := newSessionID()
		capture, err := store.NewBodyCapture(id, "request", 700)
		if err != nil {
			t.Fatalf("创建正文文件：%v", err)
		}
		_, _ = capture.Write([]byte(strings.Repeat("x", 700)))
		bodyPath, truncated := capture.Close()
		if err := store.Append(Session{
			ID: id, StartedAt: time.Now(), CompletedAt: time.Now(), Method: "POST",
			Scheme: "https", Host: "example.com", Path: "/", Protocol: "HTTP/1.1",
			RequestBodyFile: bodyPath, RequestBodyTruncated: truncated,
		}); err != nil {
			t.Fatalf("追加会话：%v", err)
		}
	}
	if size := directorySize(t, store.directory); size > store.maximumBytes {
		t.Fatalf("会话目录超过硬限制：%d > %d", size, store.maximumBytes)
	}
}

func TestHopByHopHeadersPreserveWebSocketUpgrade(t *testing.T) {
	header := http.Header{
		"Connection":       []string{"keep-alive, Upgrade"},
		"Upgrade":          []string{"websocket"},
		"Proxy-Connection": []string{"keep-alive"},
	}
	preserveProtocolUpgrade(header)
	if header.Get("Connection") != "Upgrade" || header.Get("Upgrade") != "websocket" {
		t.Fatalf("WebSocket 升级头被移除：%v", header)
	}
	if header.Get("Proxy-Connection") != "" {
		t.Fatalf("代理逐跳头未移除：%v", header)
	}
}

func TestQUICBlockIsLimitedToMatchedDomainsAndPressure(t *testing.T) {
	upstream := newTLSTestServer(t)
	defer upstream.Close()
	engine, _ := newTestEngine(t, upstream)
	tunnel := engine.upstream.(*loopbackTunnel)

	matched := &testUDPPacket{}
	engine.HandleUDPPacket(matched, &C.Metadata{Host: "example.com", DstPort: 443})
	if !matched.dropped || tunnel.udpCalls != 0 {
		t.Fatalf("命中域名的 QUIC 未被阻断：dropped=%t calls=%d", matched.dropped, tunnel.udpCalls)
	}

	bypassed := &testUDPPacket{}
	engine.HandleUDPPacket(bypassed, &C.Metadata{Host: "other.example", DstPort: 443})
	if bypassed.dropped || tunnel.udpCalls != 1 {
		t.Fatalf("未命中域名的 UDP 未旁路：dropped=%t calls=%d", bypassed.dropped, tunnel.udpCalls)
	}

	engine.SetPressure(PressureEmergency)
	underPressure := &testUDPPacket{}
	engine.HandleUDPPacket(underPressure, &C.Metadata{Host: "example.com", DstPort: 443})
	if underPressure.dropped || tunnel.udpCalls != 2 {
		t.Fatalf("紧急内存压力下 QUIC 未恢复普通代理：dropped=%t calls=%d", underPressure.dropped, tunnel.udpCalls)
	}
}

func newTLSTestServer(t *testing.T) *httptest.Server {
	t.Helper()
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/h2" {
			_, _ = io.WriteString(writer, "http2")
			return
		}
		body, _ := io.ReadAll(request.Body)
		_, _ = io.WriteString(writer, "received:"+string(body))
	}))
	server.EnableHTTP2 = true
	server.StartTLS()
	return server
}

func newTestEngine(t *testing.T, upstream *httptest.Server) (*Engine, *x509.CertPool) {
	t.Helper()
	certificateDER, privateKeyDER := makeTestCA(t)
	configuration, err := json.Marshal(RuntimeConfiguration{
		Policy: Policy{
			Enabled: true, IncludedDomains: []string{"example.com"}, CaptureBodies: true,
			BlockQUIC: true, MaximumBodyBytes: 1024, MaximumStorageBytes: 1024 * 1024,
		},
		CACertificateDER: certificateDER,
		CAPrivateKeyDER:  privateKeyDER,
		StorageDirectory: t.TempDir(),
	})
	if err != nil {
		t.Fatalf("编码测试配置：%v", err)
	}
	tunnel := &loopbackTunnel{address: upstream.Listener.Addr().String(), callback: utils.NewCallback[P.RuleProvider]()}
	engine, err := New(configuration, tunnel)
	if err != nil {
		t.Fatalf("创建解密引擎：%v", err)
	}
	upstreamRoots := x509.NewCertPool()
	upstreamRoots.AddCert(upstream.Certificate())
	engine.transport.TLSClientConfig.RootCAs = upstreamRoots
	clientRoots := x509.NewCertPool()
	certificate, err := x509.ParseCertificate(certificateDER)
	if err != nil {
		t.Fatalf("解析测试 CA：%v", err)
	}
	clientRoots.AddCert(certificate)
	return engine, clientRoots
}

func makeTestCA(t *testing.T) ([]byte, []byte) {
	t.Helper()
	privateKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("生成测试 CA 私钥：%v", err)
	}
	serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "ios-momo 测试 CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign | x509.KeyUsageDigitalSignature,
	}
	certificateDER, err := x509.CreateCertificate(rand.Reader, template, template, &privateKey.PublicKey, privateKey)
	if err != nil {
		t.Fatalf("签发测试 CA：%v", err)
	}
	privateKeyDER, err := x509.MarshalECPrivateKey(privateKey)
	if err != nil {
		t.Fatalf("编码测试 CA 私钥：%v", err)
	}
	return certificateDER, privateKeyDER
}

func awaitSession(t *testing.T, engine *Engine) Session {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		page, err := engine.store.Page(0, 1)
		if err != nil {
			t.Fatalf("读取会话：%v", err)
		}
		if len(page.Sessions) == 1 {
			return page.Sessions[0]
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("等待解密会话超时")
	return Session{}
}

func directorySize(t *testing.T, directory string) int64 {
	t.Helper()
	var size int64
	err := filepath.Walk(directory, func(_ string, info os.FileInfo, err error) error {
		if err == nil && !info.IsDir() {
			size += info.Size()
		}
		return err
	})
	if err != nil {
		t.Fatalf("统计会话目录：%v", err)
	}
	return size
}

type loopbackTunnel struct {
	address  string
	callback *utils.Callback[P.RuleProvider]
	udpCalls int
}

func (t *loopbackTunnel) HandleTCPConn(connection net.Conn, _ *C.Metadata) {
	defer connection.Close()
	upstream, err := net.Dial("tcp", t.address)
	if err != nil {
		return
	}
	defer upstream.Close()
	copyDone := make(chan struct{})
	go func() {
		_, _ = io.Copy(upstream, connection)
		if tcp, ok := upstream.(*net.TCPConn); ok {
			_ = tcp.CloseWrite()
		}
		close(copyDone)
	}()
	_, _ = io.Copy(connection, upstream)
	<-copyDone
}

func (t *loopbackTunnel) HandleUDPPacket(C.UDPPacket, *C.Metadata) { t.udpCalls++ }
func (t *loopbackTunnel) NatTable() C.NatTable                     { return nil }
func (t *loopbackTunnel) Providers() map[string]P.ProxyProvider    { return nil }
func (t *loopbackTunnel) RuleProviders() map[string]P.RuleProvider { return nil }
func (t *loopbackTunnel) RuleUpdateCallback() *utils.Callback[P.RuleProvider] {
	return t.callback
}

func headerValue(headers map[string][]string, key string) string {
	values := headers[http.CanonicalHeaderKey(key)]
	if len(values) == 0 {
		return ""
	}
	return values[0]
}

type testUDPPacket struct {
	dropped bool
}

func (p *testUDPPacket) Data() []byte                            { return nil }
func (p *testUDPPacket) WriteBack([]byte, net.Addr) (int, error) { return 0, nil }
func (p *testUDPPacket) Drop()                                   { p.dropped = true }
func (p *testUDPPacket) LocalAddr() net.Addr                     { return nil }
