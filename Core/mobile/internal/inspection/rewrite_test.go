package inspection

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"golang.org/x/net/http2"
)

func TestRewritePipelineHTTP11UsesDeclaredOrder(t *testing.T) {
	upstream := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		body, _ := io.ReadAll(request.Body)
		writer.Header().Set("X-Upstream", "old")
		writer.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(writer, `{"path":"`+request.URL.Path+`","body":"`+string(body)+
			`","header":"`+request.Header.Get("X-Request")+`","script":"`+
			request.Header.Get("X-Request-Script")+`","stage":"upstream"}`)
	}))
	upstream.StartTLS()
	defer upstream.Close()

	rules := []RewriteRule{
		rewriteRule("url", rewriteURL, `^https://example\.com/source$`, "header", "", "", "https://example.com/target"),
		rewriteRule("请求头", rewriteRequestHeader, `^https://example\.com/target$`, "header-add", "X-Request", "header", ""),
		{
			ID: "request-body", Name: "请求正文", Enabled: true, Kind: rewriteRequestBody,
			URLPattern: `^https://example\.com/target$`, MaximumBodyBytes: 128 * 1024,
			Replacements: []RewriteReplacement{{Pattern: "hello", Replacement: "body"}},
		},
		{
			ID: "request-script", Name: "请求脚本", Enabled: true, Kind: rewriteRequestScript,
			URLPattern: `^https://example\.com/target$`, MaximumBodyBytes: 128 * 1024,
			Script: `$done({headers: Object.assign({}, $request.headers, {"X-Request-Script":"yes"})});`,
		},
		rewriteRule("响应头", rewriteResponseHeader, `^https://example\.com/target$`, "header-replace", "X-Upstream", "new", ""),
		{
			ID: "response-body", Name: "响应正文", Enabled: true, Kind: rewriteResponseBody,
			URLPattern: `^https://example\.com/target$`, MaximumBodyBytes: 128 * 1024,
			Replacements: []RewriteReplacement{{Pattern: "upstream", Replacement: "body"}},
		},
		{
			ID: "response-script", Name: "响应脚本", Enabled: true, Kind: rewriteResponseScript,
			URLPattern: `^https://example\.com/target$`, RequiresBody: true,
			MaximumBodyBytes: 128 * 1024,
			Script:           `$done({status: 202, body: $response.body.replace("\"stage\":\"body\"", "\"stage\":\"script\""), headers: Object.assign({}, $response.headers, {"X-Response-Script":"yes"})});`,
		},
	}
	engine, roots := newRewriteTestEngine(t, upstream, rules, []string{"example.com"})
	defer engine.transport.CloseIdleConnections()

	client, server := net.Pipe()
	go engine.HandleTCPConn(server, testMetadata(443))
	tlsClient := tls.Client(client, &tls.Config{
		RootCAs: roots, ServerName: "example.com", NextProtos: []string{"http/1.1"},
		MinVersion: tls.VersionTLS12,
	})
	if err := tlsClient.Handshake(); err != nil {
		t.Fatalf("与重写 MITM 握手失败：%v", err)
	}
	_, _ = io.WriteString(tlsClient, "POST /source HTTP/1.1\r\nHost: example.com\r\nContent-Type: text/plain\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello")
	response, err := http.ReadResponse(bufio.NewReader(tlsClient), nil)
	if err != nil {
		t.Fatalf("读取重写响应：%v", err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	_ = tlsClient.Close()
	if response.StatusCode != 202 || response.Header.Get("X-Upstream") != "new" || response.Header.Get("X-Response-Script") != "yes" {
		t.Fatalf("响应头或状态未按顺序改写：status=%d headers=%v", response.StatusCode, response.Header)
	}
	text := string(body)
	for _, expected := range []string{`"path":"/target"`, `"body":"body"`, `"header":"header"`, `"script":"yes"`, `"stage":"script"`} {
		if !strings.Contains(text, expected) {
			t.Fatalf("重写正文缺少 %s：%s", expected, text)
		}
	}
	session := awaitSession(t, engine)
	if len(session.RewriteRules) != len(rules) || session.RewriteError != "" {
		t.Fatalf("会话重写轨迹不完整：rules=%v error=%q notes=%v", session.RewriteRules, session.RewriteError, session.RewriteNotes)
	}
}

func TestRewriteMockSkipsUpstreamAndCanBeRewritten(t *testing.T) {
	upstreamCalls := 0
	upstream := httptest.NewUnstartedServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		upstreamCalls++
	}))
	upstream.StartTLS()
	defer upstream.Close()
	rules := []RewriteRule{
		{
			ID: "mock", Name: "本地 Mock", Enabled: true, Kind: rewriteMock,
			URLPattern: `^https://example\.com/mock$`, StatusCode: 201,
			Headers:    map[string]string{"Content-Type": "application/json"},
			BodyBase64: base64.StdEncoding.EncodeToString([]byte(`{"value":"mock"}`)),
		},
		{
			ID: "mock-body", Name: "Mock 正文重写", Enabled: true, Kind: rewriteResponseBody,
			URLPattern: `^https://example\.com/mock$`, MaximumBodyBytes: 128 * 1024,
			Replacements: []RewriteReplacement{{Pattern: "mock", Replacement: "rewritten"}},
		},
	}
	engine, roots := newRewriteTestEngine(t, upstream, rules, []string{"example.com"})
	client, server := net.Pipe()
	go engine.HandleTCPConn(server, testMetadata(443))
	tlsClient := tls.Client(client, &tls.Config{RootCAs: roots, ServerName: "example.com", MinVersion: tls.VersionTLS12})
	if err := tlsClient.Handshake(); err != nil {
		t.Fatal(err)
	}
	_, _ = io.WriteString(tlsClient, "GET /mock HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
	response, err := http.ReadResponse(bufio.NewReader(tlsClient), nil)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	_ = tlsClient.Close()
	if upstreamCalls != 0 || response.StatusCode != 201 || string(body) != `{"value":"rewritten"}` {
		t.Fatalf("Mock 结果错误：calls=%d status=%d body=%q", upstreamCalls, response.StatusCode, body)
	}
}

func TestRewriteHTTP2Response(t *testing.T) {
	upstream := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		writer.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(writer, `{"value":"old"}`)
	}))
	upstream.EnableHTTP2 = true
	upstream.StartTLS()
	defer upstream.Close()
	rules := []RewriteRule{
		rewriteRule("H2 响应头", rewriteResponseHeader, `^https://example\.com/h2$`, "header-add", "X-H2-Rewrite", "yes", ""),
		{
			ID: "h2-body", Name: "H2 正文", Enabled: true, Kind: rewriteResponseBody,
			URLPattern: `^https://example\.com/h2$`, MaximumBodyBytes: 128 * 1024,
			Replacements: []RewriteReplacement{{Pattern: "old", Replacement: "new"}},
		},
	}
	engine, roots := newRewriteTestEngine(t, upstream, rules, []string{"example.com"})
	transport := &http2.Transport{
		TLSClientConfig: &tls.Config{
			RootCAs: roots, ServerName: "example.com", NextProtos: []string{"h2"},
			MinVersion: tls.VersionTLS12,
		},
		DialTLSContext: func(ctx context.Context, _, _ string, _ *tls.Config) (net.Conn, error) {
			client, server := net.Pipe()
			go engine.HandleTCPConn(server, testMetadata(443))
			connection := tls.Client(client, &tls.Config{
				RootCAs: roots, ServerName: "example.com", NextProtos: []string{"h2"},
				MinVersion: tls.VersionTLS12,
			})
			return connection, connection.HandshakeContext(ctx)
		},
	}
	response, err := (&http.Client{Transport: transport}).Get("https://example.com/h2")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	transport.CloseIdleConnections()
	if response.Header.Get("X-H2-Rewrite") != "yes" || string(body) != `{"value":"new"}` {
		t.Fatalf("HTTP/2 重写失败：headers=%v body=%q", response.Header, body)
	}
	if session := awaitSession(t, engine); session.Protocol != "HTTP/2.0" || len(session.RewriteRules) != 2 {
		t.Fatalf("HTTP/2 重写轨迹错误：%+v", session)
	}
}

func TestPlainHTTPRewriteDoesNotRequireCA(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.WriteString(writer, request.Header.Get("X-Plain"))
	}))
	defer upstream.Close()
	rule := rewriteRule("明文请求头", rewriteRequestHeader, `^http://example\.com/`, "header-add", "X-Plain", "rewritten", "")
	configuration, _ := json.Marshal(RuntimeConfiguration{
		Rewrite: RewriteConfiguration{Groups: []RewriteGroup{{
			ID: "plain", Name: "明文", Enabled: true, Rules: []RewriteRule{rule},
		}}},
		StorageDirectory: t.TempDir(),
	})
	engine, err := New(configuration, &loopbackTunnel{
		address: upstream.Listener.Addr().String(), callback: utils.NewCallback[P.RuleProvider](),
	})
	if err != nil {
		t.Fatalf("创建明文重写引擎：%v", err)
	}
	if engine.authority != nil {
		t.Fatal("明文 HTTP 重写不应加载 CA")
	}
	client, server := net.Pipe()
	go engine.HandleTCPConn(server, testMetadata(80))
	_, _ = io.WriteString(client, "GET /plain HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
	response, err := http.ReadResponse(bufio.NewReader(client), nil)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	_ = client.Close()
	if string(body) != "rewritten" {
		t.Fatalf("明文 HTTP 未重写：%q", body)
	}
}

func TestRewriteBodyBudgetAndPressureFallback(t *testing.T) {
	configuration := RewriteConfiguration{
		MaximumBodyBytes: 128 * 1024, TotalBufferBytes: 128 * 1024,
		Groups: []RewriteGroup{{
			ID: "budget", Name: "预算", Enabled: true,
			Rules: []RewriteRule{{
				ID: "body", Name: "正文", Enabled: true, Kind: rewriteRequestBody,
				URLPattern: `^http://example\.com/`, MaximumBodyBytes: 128 * 1024,
				Replacements: []RewriteReplacement{{Pattern: "a", Replacement: "b"}},
			}},
		}},
	}
	rewriter, err := newCompiledRewriteEngine(configuration)
	if err != nil {
		t.Fatal(err)
	}
	reservation := int64(2 * (128*1024 + 1))
	if rewriter.budget.acquire(reservation) == false {
		t.Fatal("第一次预算申请失败")
	}
	if rewriter.budget.acquire(1) {
		t.Fatal("并发正文预算允许超配")
	}
	rewriter.budget.release(reservation)

	upstream := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		body, _ := io.ReadAll(request.Body)
		_, _ = writer.Write(body)
	}))
	defer upstream.Close()
	rule := rewriteRule("压力头", rewriteRequestHeader, `^http://example\.com/`, "header-add", "X-Pressure", "yes", "")
	bodyRule := RewriteRule{
		ID: "pressure-body", Name: "压力正文", Enabled: true, Kind: rewriteRequestBody,
		URLPattern: `^http://example\.com/`, MaximumBodyBytes: 128 * 1024,
		Replacements: []RewriteReplacement{{Pattern: "old", Replacement: "new"}},
	}
	engine := newPlainRewriteEngine(t, upstream, []RewriteRule{rule, bodyRule})
	engine.SetPressure(PressureCleanup)
	request := httptest.NewRequest(http.MethodPost, "http://example.com/", strings.NewReader("old"))
	request.Header.Set("Content-Type", "text/plain")
	recorder := httptest.NewRecorder()
	engine.handleRequest(recorder, request, testMetadata(80), "http", "")
	if recorder.Body.String() != "old" {
		t.Fatalf("清理压力下仍执行了正文重写：%q", recorder.Body.String())
	}
	if awaitSession(t, engine).RewriteRules[0] != "测试 / 压力头" {
		t.Fatalf("清理压力下 Header 重写未保留")
	}
}

func TestInvalidRewriteConfigurationDisablesOnlyRewrite(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer upstream.Close()
	configuration, _ := json.Marshal(RuntimeConfiguration{
		Rewrite: RewriteConfiguration{Groups: []RewriteGroup{{
			ID: "invalid", Name: "损坏规则", Enabled: true,
			Rules: []RewriteRule{{
				ID: "invalid-regex", Name: "无效正则", Enabled: true,
				Kind: rewriteRequestHeader, URLPattern: "(", Operation: "header-add",
				Target: "X-Test", Value: "1",
			}},
		}}},
		StorageDirectory: t.TempDir(),
	})
	engine, err := New(configuration, &loopbackTunnel{
		address: upstream.Listener.Addr().String(), callback: utils.NewCallback[P.RuleProvider](),
	})
	if err != nil {
		t.Fatalf("损坏重写规则不应阻止普通代理启动：%v", err)
	}
	if engine.Enabled() {
		t.Fatal("损坏规则没有被整体停用")
	}
	status, _ := engine.StatusJSON()
	if !strings.Contains(string(status), "rewriteError") || !strings.Contains(string(status), "URL 正则") {
		t.Fatalf("运行状态没有暴露重写配置错误：%s", status)
	}
}

func TestRequestScriptRejectsInvalidLocalStatusAndHeaders(t *testing.T) {
	for _, testCase := range []struct {
		name   string
		script string
	}{
		{"状态码", `$done({response:{status:999,body:"bad"}});`},
		{"Header", `$done({headers:{"X-Test":"bad\nvalue"}});`},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			rule := RewriteRule{
				ID: testCase.name, Name: testCase.name, Enabled: true, Kind: rewriteRequestScript,
				URLPattern: `.*`, Script: testCase.script, MaximumBodyBytes: 128 * 1024,
			}
			rewriter, err := newCompiledRewriteEngine(RewriteConfiguration{Groups: []RewriteGroup{{
				ID: "script-boundary", Name: "脚本边界", Enabled: true, Rules: []RewriteRule{rule},
			}}})
			if err != nil {
				t.Fatal(err)
			}
			request := httptest.NewRequest(http.MethodGet, "http://example.com/", nil)
			trace := rewriteTrace{}
			_, response := rewriter.runRequestScript(
				rewriter.scriptRule(rewriteRequestScript, request.URL.String()),
				request, nil, false, "id", &trace,
			)
			if response != nil || trace.Error == "" {
				t.Fatalf("非法脚本输出未被拒绝：response=%v trace=%+v", response, trace)
			}
		})
	}
}

func TestRewriteBodySkipsCompressedBinaryAndGRPC(t *testing.T) {
	for _, testCase := range []struct {
		name    string
		headers http.Header
		reason  string
	}{
		{"压缩", http.Header{"Content-Encoding": []string{"gzip"}}, "Content-Encoding"},
		{"gRPC", http.Header{"Content-Type": []string{"application/grpc+proto"}}, "gRPC"},
		{"二进制", http.Header{"Content-Type": []string{"application/octet-stream"}}, "非文本"},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			eligible, reason := rewriteBodyEligible(testCase.headers)
			if eligible || !strings.Contains(reason, testCase.reason) {
				t.Fatalf("不适合正文重写的响应未跳过：eligible=%t reason=%q", eligible, reason)
			}
		})
	}
}

func TestRewriteURLAndHeaderActions(t *testing.T) {
	configuration := RewriteConfiguration{Groups: []RewriteGroup{{
		ID: "actions", Name: "动作", Enabled: true,
		Rules: []RewriteRule{
			rewriteRule("删除", rewriteRequestHeader, `.*`, "header-del", "X-Delete", "", ""),
			rewriteRule("替换", rewriteRequestHeader, `.*`, "header-replace", "X-Replace", "new", ""),
			rewriteRule("正则", rewriteRequestHeader, `.*`, "header-replace-regex", "X-Regex", "old", "new"),
			rewriteRule("重定向", rewriteURL, `^http://example\.com/redirect$`, "307", "", "", "http://example.com/new"),
		},
	}}}
	rewriter, err := newCompiledRewriteEngine(configuration)
	if err != nil {
		t.Fatal(err)
	}
	request := httptest.NewRequest(http.MethodGet, "http://example.com/plain", nil)
	request.Header.Set("X-Delete", "yes")
	request.Header.Set("X-Replace", "old")
	request.Header.Set("X-Regex", "old-value")
	trace := rewriteTrace{}
	rewriter.applyHeaders(rewriteRequestHeader, request.URL.String(), request.Header, request, &trace)
	if request.Header.Get("X-Delete") != "" || request.Header.Get("X-Replace") != "new" || request.Header.Get("X-Regex") != "new-value" {
		t.Fatalf("Header 操作结果错误：%v", request.Header)
	}
	redirectRequest := httptest.NewRequest(http.MethodGet, "http://example.com/redirect", nil)
	local := rewriter.applyURL(redirectRequest, &trace)
	if local == nil || local.StatusCode != 307 || local.Headers.Get("Location") != "http://example.com/new" {
		t.Fatalf("URL 重定向结果错误：%+v", local)
	}
}

func TestRewriteScriptTimeoutIsContained(t *testing.T) {
	rule := RewriteRule{
		ID: "loop", Name: "死循环", Enabled: true, Kind: rewriteRequestScript,
		URLPattern: `.*`, Script: `while (true) {}`,
		MaximumBodyBytes: 128 * 1024,
	}
	rewriter, err := newCompiledRewriteEngine(RewriteConfiguration{
		ScriptTimeoutMilliseconds: 20,
		Groups:                    []RewriteGroup{{ID: "script", Name: "脚本", Enabled: true, Rules: []RewriteRule{rule}}},
	})
	if err != nil {
		t.Fatal(err)
	}
	reference := rewriter.scriptRule(rewriteRequestScript, "http://example.com/")
	request := httptest.NewRequest(http.MethodGet, "http://example.com/", nil)
	trace := rewriteTrace{}
	started := time.Now()
	_, response := rewriter.runRequestScript(reference, request, nil, false, "id", &trace)
	if response != nil || !strings.Contains(trace.Error, "时间限制") || time.Since(started) > time.Second {
		t.Fatalf("脚本超时未被收敛：response=%v error=%q elapsed=%s", response, trace.Error, time.Since(started))
	}
}

func rewriteRule(
	name string,
	kind RewriteRuleKind,
	pattern string,
	operation string,
	target string,
	value string,
	replacement string,
) RewriteRule {
	return RewriteRule{
		ID: strings.ReplaceAll(name, " ", "-"), Name: name, Enabled: true,
		Kind: kind, URLPattern: pattern, Operation: operation, Target: target,
		Value: value, Replacement: replacement, MaximumBodyBytes: 128 * 1024,
	}
}

func newRewriteTestEngine(
	t *testing.T,
	upstream *httptest.Server,
	rules []RewriteRule,
	hosts []string,
) (*Engine, *x509.CertPool) {
	t.Helper()
	certificateDER, privateKeyDER := makeTestCA(t)
	configuration, _ := json.Marshal(RuntimeConfiguration{
		Policy: Policy{MaximumStorageBytes: 1024 * 1024},
		Rewrite: RewriteConfiguration{
			Groups: []RewriteGroup{{
				ID: "rewrite", Name: "测试", Enabled: true,
				IncludedDomains: hosts, Rules: rules,
			}},
		},
		CACertificateDER: certificateDER, CAPrivateKeyDER: privateKeyDER,
		StorageDirectory: t.TempDir(),
	})
	tunnel := &loopbackTunnel{address: upstream.Listener.Addr().String(), callback: utils.NewCallback[P.RuleProvider]()}
	engine, err := New(configuration, tunnel)
	if err != nil {
		t.Fatalf("创建重写引擎：%v", err)
	}
	upstreamRoots := x509.NewCertPool()
	upstreamRoots.AddCert(upstream.Certificate())
	engine.transport.TLSClientConfig.RootCAs = upstreamRoots
	clientRoots := x509.NewCertPool()
	certificate, _ := x509.ParseCertificate(certificateDER)
	clientRoots.AddCert(certificate)
	return engine, clientRoots
}

func newPlainRewriteEngine(t *testing.T, upstream *httptest.Server, rules []RewriteRule) *Engine {
	t.Helper()
	configuration, _ := json.Marshal(RuntimeConfiguration{
		Policy: Policy{MaximumStorageBytes: 1024 * 1024},
		Rewrite: RewriteConfiguration{Groups: []RewriteGroup{{
			ID: "plain", Name: "测试", Enabled: true, Rules: rules,
		}}},
		StorageDirectory: t.TempDir(),
	})
	engine, err := New(configuration, &loopbackTunnel{
		address: upstream.Listener.Addr().String(), callback: utils.NewCallback[P.RuleProvider](),
	})
	if err != nil {
		t.Fatal(err)
	}
	return engine
}

func testMetadata(port uint16) *C.Metadata {
	return &C.Metadata{
		NetWork: C.TCP, Type: C.TUN, DstIP: netip.MustParseAddr("203.0.113.8"),
		DstPort: port, Host: "example.com",
	}
}

func TestRewriteBodyReaderRestoresOversizedStream(t *testing.T) {
	rewriter := &compiledRewriteEngine{budget: &rewriteBodyBudget{limit: 16}, maximumBody: 8}
	request := httptest.NewRequest(http.MethodPost, "http://example.com", bytes.NewBufferString("123456789"))
	request.ContentLength = -1
	trace := rewriteTrace{}
	buffered := rewriter.bufferRequestBody(request, 8, &trace)
	defer buffered.release()
	body, _ := io.ReadAll(request.Body)
	if buffered.available || string(body) != "123456789" {
		t.Fatalf("超限正文没有原样恢复：available=%t body=%q", buffered.available, body)
	}
}

func TestProtocolProbeReplaysUnknownTCP(t *testing.T) {
	client, server := net.Pipe()
	go func() {
		_, _ = io.WriteString(client, "SSH-2.0-test\r\n")
	}()
	protocol, replayed := probeProtocol(server)
	if protocol != protocolUnknown {
		t.Fatalf("SSH 被误判为 HTTP/TLS：%v", protocol)
	}
	prefix := make([]byte, len("SSH-2.0-test\r\n"))
	if _, err := io.ReadFull(replayed, prefix); err != nil || string(prefix) != "SSH-2.0-test\r\n" {
		t.Fatalf("普通 TCP 前缀未回放：%q err=%v", prefix, err)
	}
	_ = client.Close()
	_ = server.Close()
}
