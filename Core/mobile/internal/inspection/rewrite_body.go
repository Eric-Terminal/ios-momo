package inspection

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
)

type rewriteBodyPlan struct {
	rules  []ruleReference
	script *ruleReference
	limit  int
}

type rewriteBodyLease struct {
	budget *rewriteBodyBudget
	bytes  int64
	once   sync.Once
}

type bufferedRewriteBody struct {
	data      []byte
	available bool
	lease     *rewriteBodyLease
}

func (r *compiledRewriteEngine) planBody(
	bodyKind RewriteRuleKind,
	scriptKind RewriteRuleKind,
	requestURL string,
) rewriteBodyPlan {
	plan := rewriteBodyPlan{rules: r.bodyRules(bodyKind, requestURL)}
	plan.script = r.scriptRule(scriptKind, requestURL)
	if len(plan.rules) > 0 {
		plan.limit = r.maximumBody
	}
	if plan.script != nil && plan.script.rule.RequiresBody {
		plan.limit = max(plan.limit, plan.script.rule.MaximumBodyBytes)
	}
	plan.limit = min(plan.limit, r.maximumBody)
	return plan
}

func (r *compiledRewriteEngine) bufferRequestBody(
	request *http.Request,
	limit int,
	trace *rewriteTrace,
) bufferedRewriteBody {
	if request.Body == nil || request.Body == http.NoBody || limit <= 0 {
		return bufferedRewriteBody{data: []byte{}, available: true}
	}
	if request.ContentLength > int64(limit) {
		trace.note(fmt.Sprintf("请求正文超过 %d 字节，已跳过正文重写", limit))
		return bufferedRewriteBody{}
	}
	return r.bufferBody(request.Body, limit, func(body io.ReadCloser) {
		request.Body = body
	}, "请求", trace)
}

func (r *compiledRewriteEngine) bufferResponseBody(
	response *http.Response,
	limit int,
	trace *rewriteTrace,
) bufferedRewriteBody {
	if response.Body == nil || response.Body == http.NoBody || limit <= 0 {
		return bufferedRewriteBody{data: []byte{}, available: true}
	}
	if response.ContentLength > int64(limit) {
		trace.note(fmt.Sprintf("响应正文超过 %d 字节，已跳过正文重写", limit))
		return bufferedRewriteBody{}
	}
	return r.bufferBody(response.Body, limit, func(body io.ReadCloser) {
		response.Body = body
	}, "响应", trace)
}

func (r *compiledRewriteEngine) bufferBody(
	original io.ReadCloser,
	limit int,
	replace func(io.ReadCloser),
	label string,
	trace *rewriteTrace,
) bufferedRewriteBody {
	reservation := int64(limit + 1)
	if !r.budget.acquire(reservation) {
		trace.note(label + "正文缓冲预算不足，已跳过正文重写")
		return bufferedRewriteBody{}
	}
	lease := &rewriteBodyLease{budget: r.budget, bytes: reservation}
	prefix, err := io.ReadAll(io.LimitReader(original, reservation))
	if err != nil {
		replace(&multiReadCloser{Reader: io.MultiReader(bytes.NewReader(prefix), original), closer: original})
		trace.note(label + "正文读取失败，已原样透传")
		return bufferedRewriteBody{lease: lease}
	}
	if len(prefix) > limit {
		replace(&multiReadCloser{Reader: io.MultiReader(bytes.NewReader(prefix), original), closer: original})
		trace.note(fmt.Sprintf("%s正文超过 %d 字节，已跳过正文重写", label, limit))
		return bufferedRewriteBody{lease: lease}
	}
	_ = original.Close()
	replace(newBufferedRequestBody(prefix))
	return bufferedRewriteBody{data: prefix, available: true, lease: lease}
}

func (b bufferedRewriteBody) release() {
	if b.lease != nil {
		b.lease.release()
	}
}

func (l *rewriteBodyLease) release() {
	if l == nil {
		return
	}
	l.once.Do(func() { l.budget.release(l.bytes) })
}

func newBufferedRequestBody(data []byte) io.ReadCloser {
	if len(data) == 0 {
		return http.NoBody
	}
	return io.NopCloser(bytes.NewReader(data))
}

func setRequestBody(request *http.Request, data []byte) {
	request.Body = newBufferedRequestBody(data)
	request.ContentLength = int64(len(data))
	request.TransferEncoding = nil
	request.Header.Set("Content-Length", strconv.Itoa(len(data)))
	request.Header.Del("Transfer-Encoding")
}

func setResponseBody(response *http.Response, data []byte) {
	response.Body = newBufferedRequestBody(data)
	response.ContentLength = int64(len(data))
	response.TransferEncoding = nil
	response.Header.Set("Content-Length", strconv.Itoa(len(data)))
	response.Header.Del("Transfer-Encoding")
	for _, key := range []string{"Content-Md5", "Digest", "Etag"} {
		response.Header.Del(key)
	}
}

func rewriteBodyEligible(headers http.Header) (bool, string) {
	encoding := strings.TrimSpace(strings.ToLower(headers.Get("Content-Encoding")))
	if encoding != "" && encoding != "identity" {
		return false, "正文仍带 Content-Encoding，已跳过重写"
	}
	contentType := strings.ToLower(headers.Get("Content-Type"))
	if strings.HasPrefix(contentType, "application/grpc") {
		return false, "gRPC 消息体不参与正文重写"
	}
	if contentType == "" || strings.HasPrefix(contentType, "text/") {
		return true, ""
	}
	for _, marker := range []string{
		"application/json", "application/javascript", "application/xml",
		"application/x-www-form-urlencoded", "+json", "+xml",
	} {
		if strings.Contains(contentType, marker) {
			return true, ""
		}
	}
	return false, "非文本正文已跳过重写"
}

type multiReadCloser struct {
	io.Reader
	closer io.Closer
}

func (r *multiReadCloser) Close() error { return r.closer.Close() }
