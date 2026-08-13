package inspection

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/log"
	"golang.org/x/net/http2"
)

type PressureLevel int32

const (
	PressureNormal PressureLevel = iota
	PressureCleanup
	PressureEmergency
	PressureDisabled
)

type Engine struct {
	upstream       C.Tunnel
	providerTunnel P.Tunnel
	policy         Policy
	authority      *certificateAuthority
	store          *sessionStore
	rewriter       *compiledRewriteEngine
	transport      *http.Transport
	pressure       atomic.Int32
	active         atomic.Int64
	captured       atomic.Int64
	quicMutex      sync.Mutex
	quicLogTimes   map[string]time.Time
	rewriteError   string
}

func New(data []byte, upstream C.Tunnel) (*Engine, error) {
	configuration, certificate, privateKey, err := parseConfiguration(data)
	if err != nil {
		return nil, err
	}
	defer clear(configuration.CAPrivateKeyDER)
	providerTunnel, ok := upstream.(P.Tunnel)
	if !ok {
		return nil, errors.New("mihomo Tunnel 缺少 Provider 接口")
	}
	store, err := newSessionStore(
		configuration.StorageDirectory,
		configuration.Policy.MaximumStorageBytes,
	)
	if err != nil {
		return nil, fmt.Errorf("打开 HTTPS 解密会话存储：%w", err)
	}
	engine := &Engine{
		upstream:       upstream,
		providerTunnel: providerTunnel,
		policy:         configuration.Policy,
		store:          store,
		quicLogTimes:   make(map[string]time.Time),
	}
	engine.rewriter, err = newCompiledRewriteEngine(configuration.Rewrite)
	if err != nil {
		engine.rewriteError = sanitizeError(err)
		engine.rewriter, _ = newCompiledRewriteEngine(RewriteConfiguration{})
		log.Warnln("[Inspection] 重写配置已停用：%s", engine.rewriteError)
	}
	if certificate != nil && privateKey != nil {
		engine.authority, err = newCertificateAuthority(certificate, privateKey)
		if err != nil {
			return nil, fmt.Errorf("初始化 HTTPS 解密签发器：%w", err)
		}
	}
	engine.transport = &http.Transport{
		Proxy:                 nil,
		DialContext:           engine.dialViaTunnel,
		ForceAttemptHTTP2:     true,
		DisableCompression:    true,
		MaxIdleConns:          8,
		MaxIdleConnsPerHost:   2,
		MaxConnsPerHost:       8,
		IdleConnTimeout:       30 * time.Second,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
		ExpectContinueTimeout: time.Second,
		TLSClientConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
			NextProtos: []string{"h2", "http/1.1"},
		},
	}
	return engine, nil
}

func (e *Engine) Enabled() bool { return e.policy.Enabled || e.rewriter.Enabled() }

func (e *Engine) HandleTCPConn(connection net.Conn, metadata *C.Metadata) {
	protocol, replayedConnection := probeProtocol(connection)
	if e.pressure.Load() >= int32(PressureEmergency) {
		e.upstream.HandleTCPConn(replayedConnection, metadata)
		return
	}
	switch protocol {
	case protocolTLS:
		host, replayedTLS := captureClientHello(replayedConnection)
		if host == "" {
			host = normalizeHost(metadata.RuleHost())
		}
		if e.authority == nil || (!e.policy.Matches(host) && !e.rewriter.MatchesTLSHost(host)) {
			e.upstream.HandleTCPConn(replayedTLS, metadata)
			return
		}
		e.serveTLS(replayedTLS, metadata, host)
	case protocolHTTP:
		if e.rewriter.Enabled() {
			e.serveHTTP(replayedConnection, metadata)
			return
		}
		e.upstream.HandleTCPConn(replayedConnection, metadata)
	default:
		e.upstream.HandleTCPConn(replayedConnection, metadata)
	}
}

func (e *Engine) HandleUDPPacket(packet C.UDPPacket, metadata *C.Metadata) {
	host := normalizeHost(metadata.RuleHost())
	if e.policy.BlockQUIC && metadata.DstPort == 443 &&
		(e.policy.Matches(host) || e.rewriter.MatchesTLSHost(host)) &&
		e.pressure.Load() < int32(PressureEmergency) {
		packet.Drop()
		e.logQUICBlock(host)
		return
	}
	e.upstream.HandleUDPPacket(packet, metadata)
}

func (e *Engine) NatTable() C.NatTable                     { return e.upstream.NatTable() }
func (e *Engine) Providers() map[string]P.ProxyProvider    { return e.providerTunnel.Providers() }
func (e *Engine) RuleProviders() map[string]P.RuleProvider { return e.providerTunnel.RuleProviders() }
func (e *Engine) RuleUpdateCallback() *utils.Callback[P.RuleProvider] {
	return e.providerTunnel.RuleUpdateCallback()
}

func (e *Engine) serveTLS(connection net.Conn, metadata *C.Metadata, host string) {
	defer connection.Close()
	e.active.Add(1)
	defer e.active.Add(-1)
	certificate, err := e.authority.certificateFor(host)
	if err != nil {
		e.recordTLSFailure(host, err)
		return
	}
	server := tls.Server(connection, &tls.Config{
		Certificates: []tls.Certificate{*certificate},
		MinVersion:   tls.VersionTLS12,
		NextProtos:   []string{"h2", "http/1.1"},
	})
	handshakeContext, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	err = server.HandshakeContext(handshakeContext)
	cancel()
	if err != nil {
		e.recordTLSFailure(host, fmt.Errorf("TLS 客户端握手：%w", err))
		return
	}
	handler := http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		e.handleRequest(writer, request, metadata.Clone(), "https", host)
	})
	if server.ConnectionState().NegotiatedProtocol == "h2" {
		(&http2.Server{MaxConcurrentStreams: 32}).ServeConn(
			server,
			&http2.ServeConnOpts{Handler: handler},
		)
		return
	}
	listener := newSingleConnectionListener(server)
	httpServer := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    64 * 1024,
	}
	serveError := httpServer.Serve(listener)
	if serveError != nil && !errors.Is(serveError, http.ErrServerClosed) && !errors.Is(serveError, errSingleConnectionConsumed) {
		log.Debugln("[Inspection] HTTP/1.1 会话结束：%s", serveError)
	}
}

func (e *Engine) serveHTTP(connection net.Conn, metadata *C.Metadata) {
	defer connection.Close()
	e.active.Add(1)
	defer e.active.Add(-1)
	handler := http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		e.handleRequest(writer, request, metadata.Clone(), "http", "")
	})
	listener := newSingleConnectionListener(connection)
	server := &http.Server{
		Handler: handler, ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 64 * 1024,
	}
	serveError := server.Serve(listener)
	if serveError != nil && !errors.Is(serveError, http.ErrServerClosed) && !errors.Is(serveError, errSingleConnectionConsumed) {
		log.Debugln("[Inspection] 明文 HTTP 会话结束：%s", serveError)
	}
}

func (e *Engine) handleRequest(
	writer http.ResponseWriter,
	request *http.Request,
	metadata *C.Metadata,
	scheme string,
	tlsHost string,
) {
	startedAt := time.Now()
	trace := rewriteTrace{}
	session := Session{
		ID:        newSessionID(),
		StartedAt: startedAt,
		Method:    request.Method,
		Scheme:    scheme,
		Host:      tlsHost,
		Path:      request.URL.RequestURI(),
		Protocol:  request.Proto,
	}
	defer func() {
		session.RewriteRules = trace.Rules
		session.RewriteNotes = trace.Notes
		session.RewriteError = trace.Error
		session.CompletedAt = time.Now()
		session.DurationMilliseconds = session.CompletedAt.Sub(startedAt).Milliseconds()
		if err := e.store.Append(session); err != nil {
			log.Warnln("[Inspection] 保存会话失败：%s", err)
			return
		}
		e.captured.Add(1)
	}()

	requestHost := normalizeHost(request.Host)
	if requestHost == "" {
		requestHost = tlsHost
	}
	if tlsHost != "" && requestHost != tlsHost {
		status := http.StatusMisdirectedRequest
		session.StatusCode = &status
		session.Error = "请求 Host 与 TLS SNI 不一致"
		http.Error(writer, session.Error, status)
		return
	}

	request.URL.Scheme = scheme
	if request.URL.Host == "" {
		request.URL.Host = request.Host
	}
	request.RequestURI = ""

	var localResponse *rewriteLocalResponse
	if e.rewriter.Enabled() {
		localResponse = e.rewriter.applyURL(request, &trace)
		if localResponse == nil {
			e.rewriter.applyHeaders(
				rewriteRequestHeader, request.URL.String(), request.Header, request, &trace,
			)
			localResponse = e.rewriter.mockResponse(request.URL.String(), &trace)
		}
		if localResponse == nil && e.pressure.Load() < int32(PressureCleanup) {
			requestPlan := e.rewriter.planBody(
				rewriteRequestBody, rewriteRequestScript, request.URL.String(),
			)
			bodyEligible, bodyReason := rewriteBodyEligible(request.Header)
			var buffered bufferedRewriteBody
			if requestPlan.limit > 0 && bodyEligible {
				buffered = e.rewriter.bufferRequestBody(request, requestPlan.limit, &trace)
				defer buffered.release()
			} else if requestPlan.limit > 0 && bodyReason != "" {
				trace.note(bodyReason)
			}
			body := buffered.data
			if buffered.available {
				body = e.rewriter.applyBodyRules(requestPlan.rules, body, &trace)
			}
			if requestPlan.script != nil {
				if requestPlan.script.rule.RequiresBody && !buffered.available {
					trace.note(requestPlan.script.rule.Name + ": 正文不可用，已跳过脚本")
				} else {
					body, localResponse = e.rewriter.runRequestScript(
						requestPlan.script, request, body, buffered.available,
						session.ID, &trace,
					)
				}
			}
			if buffered.available {
				setRequestBody(request, body)
			}
		}
	}
	session.Host = normalizeHost(request.URL.Host)
	session.Path = request.URL.RequestURI()
	if e.pressure.Load() < int32(PressureEmergency) {
		session.RequestHeaders = redactedHeaders(request.Header)
	}

	var requestCapture *bodyCapture
	if e.bodyCaptureAllowed() {
		requestCapture, _ = e.store.NewBodyCapture(session.ID, "request", e.policy.MaximumBodyBytes)
	}
	var requestCaptureWriter io.Writer
	if requestCapture != nil {
		requestCaptureWriter = requestCapture
	}
	if request.Body != nil {
		request.Body = &observedReadCloser{
			ReadCloser: request.Body,
			capture:    requestCaptureWriter,
			count:      &session.RequestBytes,
		}
	}
	preserveProtocolUpgrade(request.Header)
	request = request.WithContext(context.WithValue(request.Context(), metadataContextKey{}, metadata))

	var response *http.Response
	var err error
	if localResponse != nil {
		response = makeRewriteHTTPResponse(localResponse, request)
	} else {
		response, err = e.transport.RoundTrip(request)
	}
	if requestCapture != nil {
		session.RequestBodyFile, session.RequestBodyTruncated = requestCapture.Close()
	}
	if err != nil {
		session.Error = sanitizeError(err)
		http.Error(writer, "上游连接失败。", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	requestURL := request.URL.String()
	if e.rewriter.Enabled() {
		e.rewriter.applyHeaders(
			rewriteResponseHeader, requestURL, response.Header, nil, &trace,
		)
	}

	if response.StatusCode != http.StatusSwitchingProtocols &&
		e.rewriter.Enabled() && e.pressure.Load() < int32(PressureCleanup) {
		responsePlan := e.rewriter.planBody(
			rewriteResponseBody, rewriteResponseScript, requestURL,
		)
		bodyEligible, bodyReason := rewriteBodyEligible(response.Header)
		var buffered bufferedRewriteBody
		if responsePlan.limit > 0 && bodyEligible {
			buffered = e.rewriter.bufferResponseBody(response, responsePlan.limit, &trace)
			defer buffered.release()
		} else if responsePlan.limit > 0 && bodyReason != "" {
			trace.note(bodyReason)
		}
		body := buffered.data
		if buffered.available {
			body = e.rewriter.applyBodyRules(responsePlan.rules, body, &trace)
		}
		if responsePlan.script != nil {
			if responsePlan.script.rule.RequiresBody && !buffered.available {
				trace.note(responsePlan.script.rule.Name + ": 正文不可用，已跳过脚本")
			} else {
				body = e.rewriter.runResponseScript(
					responsePlan.script, request, response, body, buffered.available,
					session.ID, &trace,
				)
			}
		}
		if buffered.available {
			setResponseBody(response, body)
		}
	}
	status := response.StatusCode
	session.StatusCode = &status
	if e.pressure.Load() < int32(PressureEmergency) {
		session.ResponseHeaders = redactedHeaders(response.Header)
	}

	if response.StatusCode == http.StatusSwitchingProtocols {
		e.handleProtocolSwitch(writer, response, &session)
		return
	}
	copyHeaders(writer.Header(), response.Header)
	writer.WriteHeader(response.StatusCode)
	var responseCapture *bodyCapture
	if e.bodyCaptureAllowed() {
		responseCapture, _ = e.store.NewBodyCapture(session.ID, "response", e.policy.MaximumBodyBytes)
	}
	buffer := make([]byte, 32*1024)
	for {
		count, readError := response.Body.Read(buffer)
		if count > 0 {
			session.ResponseBytes += int64(count)
			if responseCapture != nil {
				_, _ = responseCapture.Write(buffer[:count])
			}
			if _, writeError := writer.Write(buffer[:count]); writeError != nil {
				session.Error = sanitizeError(writeError)
				break
			}
		}
		if readError != nil {
			if !errors.Is(readError, io.EOF) {
				session.Error = sanitizeError(readError)
			}
			break
		}
	}
	if responseCapture != nil {
		session.ResponseBodyFile, session.ResponseBodyTruncated = responseCapture.Close()
	}
}

func makeRewriteHTTPResponse(local *rewriteLocalResponse, request *http.Request) *http.Response {
	headers := local.Headers
	if headers == nil {
		headers = make(http.Header)
	}
	body := append([]byte(nil), local.Body...)
	response := &http.Response{
		StatusCode: local.StatusCode,
		Status:     fmt.Sprintf("%d %s", local.StatusCode, http.StatusText(local.StatusCode)),
		Header:     headers.Clone(),
		Body:       newBufferedRequestBody(body),
		Request:    request,
	}
	setResponseBody(response, body)
	return response
}

func (e *Engine) handleProtocolSwitch(writer http.ResponseWriter, response *http.Response, session *Session) {
	hijacker, ok := writer.(http.Hijacker)
	upstream, upstreamOK := response.Body.(io.ReadWriteCloser)
	if !ok || !upstreamOK {
		session.Error = "当前 HTTP 协议不支持全双工升级"
		http.Error(writer, session.Error, http.StatusBadGateway)
		return
	}
	client, buffered, err := hijacker.Hijack()
	if err != nil {
		session.Error = sanitizeError(err)
		return
	}
	defer client.Close()
	defer upstream.Close()
	_, _ = fmt.Fprintf(buffered, "HTTP/1.1 %s\r\n", response.Status)
	_ = response.Header.Write(buffered)
	_, _ = buffered.WriteString("\r\n")
	_ = buffered.Flush()

	var wait sync.WaitGroup
	wait.Add(2)
	go func() {
		defer wait.Done()
		count, _ := io.Copy(upstream, client)
		session.RequestBytes += count
	}()
	go func() {
		defer wait.Done()
		count, _ := io.Copy(client, upstream)
		session.ResponseBytes += count
	}()
	wait.Wait()
}

func (e *Engine) dialViaTunnel(ctx context.Context, network string, address string) (net.Conn, error) {
	if network != "tcp" && network != "tcp4" && network != "tcp6" {
		return nil, fmt.Errorf("HTTPS 解密不支持上游网络 %s", network)
	}
	host, portText, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	port, err := strconv.ParseUint(portText, 10, 16)
	if err != nil {
		return nil, err
	}
	metadata, _ := ctx.Value(metadataContextKey{}).(*C.Metadata)
	if metadata == nil {
		metadata = &C.Metadata{}
	} else {
		metadata = metadata.Clone()
	}
	metadata.Type = C.INNER
	metadata.NetWork = C.TCP
	metadata.InName = "HTTPS-INSPECTION"
	metadata.Host = normalizeHost(host)
	metadata.SniffHost = ""
	metadata.DstPort = uint16(port)
	metadata.DstIP = netip.Addr{}
	if ip, parseError := netip.ParseAddr(strings.Trim(host, "[]")); parseError == nil {
		metadata.Host = ""
		metadata.DstIP = ip
	}
	client, server := net.Pipe()
	go e.upstream.HandleTCPConn(server, metadata)
	go func() {
		<-ctx.Done()
		_ = client.SetDeadline(time.Now())
	}()
	return client, nil
}

func (e *Engine) SetPressure(level PressureLevel) {
	if level < PressureNormal {
		level = PressureNormal
	}
	if level > PressureDisabled {
		level = PressureDisabled
	}
	e.pressure.Store(int32(level))
	if level >= PressureCleanup {
		e.Trim()
	}
}

func (e *Engine) Trim() {
	if e.authority != nil {
		e.authority.trim()
	}
	if e.transport != nil {
		e.transport.CloseIdleConnections()
	}
}

func (e *Engine) ClearSessions() error { return e.store.Clear() }

func (e *Engine) SessionsJSON(offset int, limit int) ([]byte, error) {
	page, err := e.store.Page(offset, limit)
	if err != nil {
		return nil, err
	}
	return json.Marshal(page)
}

func (e *Engine) StatusJSON() ([]byte, error) {
	rewriteGroups := 0
	rewriteRules := 0
	if e.rewriter != nil {
		rewriteGroups = e.rewriter.groupCount
		rewriteRules = e.rewriter.ruleCount
	}
	status := map[string]any{
		"enabled":            e.policy.Enabled,
		"pressureLevel":      e.pressure.Load(),
		"activeSessions":     e.active.Load(),
		"capturedSessions":   e.captured.Load(),
		"bodyCaptureEnabled": e.bodyCaptureAllowed(),
		"rewriteEnabled":     e.rewriter.Enabled(),
		"rewriteGroups":      rewriteGroups,
		"rewriteRules":       rewriteRules,
		"rewriteBodyEnabled": e.rewriter.Enabled() && e.pressure.Load() < int32(PressureCleanup),
	}
	if e.rewriteError != "" {
		status["rewriteError"] = e.rewriteError
	}
	return json.Marshal(status)
}

func (e *Engine) bodyCaptureAllowed() bool {
	return e.policy.CaptureBodies && e.pressure.Load() < int32(PressureCleanup)
}

func (e *Engine) recordTLSFailure(host string, err error) {
	now := time.Now()
	session := Session{
		ID:                   newSessionID(),
		StartedAt:            now,
		CompletedAt:          now,
		Method:               "TLS",
		Scheme:               "https",
		Host:                 host,
		Path:                 "/",
		Protocol:             "tls",
		DurationMilliseconds: 0,
		Error:                sanitizeError(err),
	}
	if e.store.Append(session) == nil {
		e.captured.Add(1)
	}
}

func (e *Engine) logQUICBlock(host string) {
	now := time.Now()
	e.quicMutex.Lock()
	last := e.quicLogTimes[host]
	if now.Sub(last) >= time.Minute {
		e.quicLogTimes[host] = now
		log.Debugln("[Inspection] 阻断 %s 的 UDP/443，等待客户端回退 TCP", host)
	}
	e.quicMutex.Unlock()
}

func newSessionID() string {
	bytes := make([]byte, 16)
	if _, err := rand.Read(bytes); err != nil {
		return strconv.FormatInt(time.Now().UnixNano(), 16)
	}
	return hex.EncodeToString(bytes)
}

func sanitizeError(err error) string {
	message := err.Error()
	if len(message) > 1024 {
		message = message[:1024] + "…"
	}
	return message
}

func preserveProtocolUpgrade(header http.Header) {
	upgrade := header.Get("Upgrade")
	wantsUpgrade := upgrade != "" && headerContainsToken(header.Get("Connection"), "upgrade")
	for _, key := range []string{
		"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
		"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade",
	} {
		header.Del(key)
	}
	if wantsUpgrade {
		header.Set("Connection", "Upgrade")
		header.Set("Upgrade", upgrade)
	}
}

func headerContainsToken(value string, token string) bool {
	for part := range strings.SplitSeq(value, ",") {
		if strings.EqualFold(strings.TrimSpace(part), token) {
			return true
		}
	}
	return false
}

func copyHeaders(destination http.Header, source http.Header) {
	for key, values := range source {
		for _, value := range values {
			destination.Add(key, value)
		}
	}
}

type observedReadCloser struct {
	io.ReadCloser
	capture io.Writer
	count   *int64
}

func (r *observedReadCloser) Read(buffer []byte) (int, error) {
	count, err := r.ReadCloser.Read(buffer)
	*r.count += int64(count)
	if count > 0 && r.capture != nil {
		_, _ = r.capture.Write(buffer[:count])
	}
	return count, err
}

type metadataContextKey struct{}

var errSingleConnectionConsumed = errors.New("单连接监听器已消费")

type singleConnectionListener struct {
	mutex      sync.Mutex
	connection net.Conn
	done       chan struct{}
	closeOnce  sync.Once
}

func newSingleConnectionListener(connection net.Conn) *singleConnectionListener {
	return &singleConnectionListener{connection: connection, done: make(chan struct{})}
}

func (l *singleConnectionListener) Accept() (net.Conn, error) {
	l.mutex.Lock()
	if l.connection == nil {
		l.mutex.Unlock()
		<-l.done
		return nil, errSingleConnectionConsumed
	}
	connection := l.connection
	l.connection = nil
	l.mutex.Unlock()
	return &closeNotifyingConn{Conn: connection, notify: l.Close}, nil
}

func (l *singleConnectionListener) Close() error {
	l.closeOnce.Do(func() { close(l.done) })
	return nil
}
func (l *singleConnectionListener) Addr() net.Addr { return inspectionAddress("inspection") }

type closeNotifyingConn struct {
	net.Conn
	closeOnce sync.Once
	notify    func() error
}

func (c *closeNotifyingConn) Close() error {
	err := c.Conn.Close()
	c.closeOnce.Do(func() { _ = c.notify() })
	return err
}

type inspectionAddress string

func (a inspectionAddress) Network() string { return "tcp" }
func (a inspectionAddress) String() string  { return string(a) }

var _ C.Tunnel = (*Engine)(nil)
var _ P.Tunnel = (*Engine)(nil)
