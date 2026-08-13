package inspection

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/dop251/goja"
	"golang.org/x/net/http/httpguts"
)

const maximumScriptResultBytes = 1024 * 1024

type scriptHTTPMessage struct {
	URL     string            `json:"url"`
	Method  string            `json:"method"`
	Headers map[string]string `json:"headers"`
	Body    *string           `json:"body,omitempty"`
	ID      string            `json:"id"`
	Status  int               `json:"status,omitempty"`
}

type scriptResult struct {
	URL      string                     `json:"url"`
	Headers  map[string]json.RawMessage `json:"headers"`
	Body     *string                    `json:"body"`
	Status   int                        `json:"status"`
	Response *scriptLocalResponse       `json:"response"`
}

type scriptLocalResponse struct {
	Status  int                        `json:"status"`
	Headers map[string]json.RawMessage `json:"headers"`
	Body    *string                    `json:"body"`
}

func (r *compiledRewriteEngine) runRequestScript(
	reference *ruleReference,
	request *http.Request,
	body []byte,
	bodyAvailable bool,
	sessionID string,
	trace *rewriteTrace,
) ([]byte, *rewriteLocalResponse) {
	if reference == nil {
		return body, nil
	}
	input := scriptHTTPMessage{
		URL: request.URL.String(), Method: request.Method,
		Headers: flattenHeaders(request.Header), ID: sessionID,
	}
	if reference.rule.RequiresBody && bodyAvailable {
		value := string(body)
		input.Body = &value
	}
	result, logs, err := r.executeScript(reference.rule, input, nil)
	for _, message := range logs {
		trace.note(reference.rule.Name + ": " + message)
	}
	if err != nil {
		trace.setError(reference.rule.Name + ": " + err.Error())
		return body, nil
	}
	if result == nil {
		trace.applied(reference.group.Name, reference.rule.Name)
		return body, nil
	}
	if result.URL != "" {
		if len(result.URL) > maximumRewriteURLBytes {
			trace.setError(reference.rule.Name + ": 脚本 URL 超过 64 KiB")
			return body, nil
		}
		parsed, parseError := url.Parse(result.URL)
		if parseError != nil || parsed.Scheme == "" || parsed.Host == "" {
			trace.setError(reference.rule.Name + ": 脚本返回了无效 URL")
		} else {
			request.URL = parsed
			request.Host = parsed.Host
		}
	}
	if result.Headers != nil {
		if headers, headerError := decodeScriptHeaders(result.Headers); headerError == nil {
			request.Header = headers
			if host := headers.Get("Host"); host != "" {
				request.Host = host
				request.URL.Host = host
			}
		} else {
			trace.setError(reference.rule.Name + ": " + headerError.Error())
		}
	}
	if result.Body != nil {
		if reference.rule.RequiresBody && bodyAvailable {
			if len(*result.Body) <= reference.rule.MaximumBodyBytes {
				body = []byte(*result.Body)
			} else {
				trace.note(reference.rule.Name + ": 脚本正文结果超过规则上限，已忽略")
			}
		} else {
			trace.note(reference.rule.Name + ": 未启用 requires-body，已忽略脚本正文")
		}
	}
	trace.applied(reference.group.Name, reference.rule.Name)
	if result.Response == nil {
		return body, nil
	}
	status := result.Response.Status
	if status == 0 {
		status = http.StatusOK
	}
	if status < 100 || status > 599 {
		trace.setError(reference.rule.Name + ": 本地响应状态码超出 100...599")
		return body, nil
	}
	headers, headerError := decodeScriptHeaders(result.Response.Headers)
	if headerError != nil {
		trace.setError(reference.rule.Name + ": " + headerError.Error())
		return body, nil
	}
	var responseBody []byte
	if result.Response.Body != nil {
		if len(*result.Response.Body) > maximumMockBytes {
			trace.setError(reference.rule.Name + ": 本地响应正文超过 1 MiB")
			return body, nil
		}
		responseBody = []byte(*result.Response.Body)
	}
	return body, &rewriteLocalResponse{StatusCode: status, Headers: headers, Body: responseBody}
}

func (r *compiledRewriteEngine) runResponseScript(
	reference *ruleReference,
	request *http.Request,
	response *http.Response,
	body []byte,
	bodyAvailable bool,
	sessionID string,
	trace *rewriteTrace,
) []byte {
	if reference == nil {
		return body
	}
	requestInput := scriptHTTPMessage{
		URL: request.URL.String(), Method: request.Method,
		Headers: flattenHeaders(request.Header), ID: sessionID,
	}
	responseInput := scriptHTTPMessage{
		URL: request.URL.String(), Status: response.StatusCode,
		Headers: flattenHeaders(response.Header), ID: sessionID,
	}
	if reference.rule.RequiresBody && bodyAvailable {
		value := string(body)
		responseInput.Body = &value
	}
	result, logs, err := r.executeScript(reference.rule, requestInput, &responseInput)
	for _, message := range logs {
		trace.note(reference.rule.Name + ": " + message)
	}
	if err != nil {
		trace.setError(reference.rule.Name + ": " + err.Error())
		return body
	}
	if result == nil {
		trace.applied(reference.group.Name, reference.rule.Name)
		return body
	}
	if result.Status != 0 {
		if result.Status < 100 || result.Status > 599 {
			trace.setError(reference.rule.Name + ": 响应状态码超出 100...599")
		} else {
			response.StatusCode = result.Status
			response.Status = fmt.Sprintf("%d %s", result.Status, http.StatusText(result.Status))
		}
	}
	if result.Headers != nil {
		if headers, headerError := decodeScriptHeaders(result.Headers); headerError == nil {
			response.Header = headers
		} else {
			trace.setError(reference.rule.Name + ": " + headerError.Error())
		}
	}
	if result.Body != nil {
		if reference.rule.RequiresBody && bodyAvailable {
			if len(*result.Body) <= reference.rule.MaximumBodyBytes {
				body = []byte(*result.Body)
			} else {
				trace.note(reference.rule.Name + ": 脚本正文结果超过规则上限，已忽略")
			}
		} else {
			trace.note(reference.rule.Name + ": 未启用 requires-body，已忽略脚本正文")
		}
	}
	trace.applied(reference.group.Name, reference.rule.Name)
	return body
}

func (r *compiledRewriteEngine) executeScript(
	rule *compiledRewriteRule,
	request scriptHTTPMessage,
	response *scriptHTTPMessage,
) (*scriptResult, []string, error) {
	select {
	case r.scriptGate <- struct{}{}:
		defer func() { <-r.scriptGate }()
	default:
		return nil, nil, errors.New("脚本执行器正忙，已跳过")
	}
	runtime := goja.New()
	runtime.SetMaxCallStackSize(256)
	var doneValue goja.Value
	doneCalled := false
	logs := make([]string, 0, 4)
	console := runtime.NewObject()
	logFunction := func(call goja.FunctionCall) goja.Value {
		if len(logs) >= 4 || len(call.Arguments) == 0 {
			return goja.Undefined()
		}
		logs = append(logs, boundedScriptLog(call.Arguments[0]))
		return goja.Undefined()
	}
	for _, name := range []string{"log", "info", "warn", "error", "debug"} {
		_ = console.Set(name, logFunction)
	}
	_ = runtime.Set("console", console)
	_ = runtime.Set("$request", scriptObject(request))
	if response != nil {
		_ = runtime.Set("$response", scriptObject(*response))
	}
	_ = runtime.Set("$argument", rule.Argument)
	_ = runtime.Set("$done", func(call goja.FunctionCall) goja.Value {
		doneCalled = true
		if len(call.Arguments) > 0 {
			doneValue = call.Arguments[0]
		} else {
			doneValue = goja.Undefined()
		}
		return goja.Undefined()
	})
	timer := time.AfterFunc(time.Duration(r.scriptTimeout)*time.Millisecond, func() {
		runtime.Interrupt("执行超时")
	})
	_, err := runtime.RunProgram(rule.scriptProgram)
	if !timer.Stop() {
		runtime.ClearInterrupt()
	}
	if err != nil {
		var interrupted *goja.InterruptedError
		if errors.As(err, &interrupted) {
			return nil, logs, errors.New("执行超过时间限制")
		}
		return nil, logs, fmt.Errorf("执行失败：%w", err)
	}
	if !doneCalled {
		return nil, logs, errors.New("脚本没有调用 $done()")
	}
	if doneValue == nil || goja.IsUndefined(doneValue) || goja.IsNull(doneValue) {
		return nil, logs, nil
	}
	encoded, err := json.Marshal(doneValue.Export())
	if err != nil {
		return nil, logs, fmt.Errorf("结果不可序列化：%w", err)
	}
	if len(encoded) > maximumScriptResultBytes {
		return nil, logs, errors.New("结果超过 1 MiB")
	}
	var result scriptResult
	if err := json.Unmarshal(encoded, &result); err != nil {
		return nil, logs, fmt.Errorf("结果结构无效：%w", err)
	}
	return &result, logs, nil
}

func scriptObject(message scriptHTTPMessage) map[string]any {
	result := map[string]any{
		"url": message.URL, "headers": message.Headers, "id": message.ID,
	}
	if message.Method != "" {
		result["method"] = message.Method
	}
	if message.Status != 0 {
		result["status"] = message.Status
	}
	if message.Body != nil {
		result["body"] = *message.Body
	}
	return result
}

func flattenHeaders(headers http.Header) map[string]string {
	result := make(map[string]string, len(headers))
	for key, values := range headers {
		result[key] = strings.Join(values, ", ")
	}
	return result
}

func decodeScriptHeaders(values map[string]json.RawMessage) (http.Header, error) {
	if len(values) > maximumRewriteHeaders {
		return nil, fmt.Errorf("Header 超过 %d 个", maximumRewriteHeaders)
	}
	result := make(http.Header, len(values))
	total := 0
	for key, raw := range values {
		canonical := http.CanonicalHeaderKey(key)
		if len(key) > 256 || !httpguts.ValidHeaderFieldName(key) {
			return nil, fmt.Errorf("Header 字段名 %q 无效或过长", key)
		}
		var single string
		if json.Unmarshal(raw, &single) == nil {
			if !httpguts.ValidHeaderFieldValue(single) {
				return nil, fmt.Errorf("Header %s 包含无效值", canonical)
			}
			total += len(canonical) + len(single)
			result.Set(canonical, single)
		} else {
			var multiple []string
			if json.Unmarshal(raw, &multiple) != nil {
				return nil, fmt.Errorf("Header %s 必须是字符串或字符串数组", canonical)
			}
			for _, value := range multiple {
				if !httpguts.ValidHeaderFieldValue(value) {
					return nil, fmt.Errorf("Header %s 包含无效值", canonical)
				}
				total += len(canonical) + len(value)
				result.Add(canonical, value)
			}
		}
		if total > maximumRewriteHeaderBytes {
			return nil, errors.New("脚本返回的全部 Header 超过 64 KiB")
		}
	}
	return result, nil
}

func boundedScriptLog(value goja.Value) string {
	exported := value.Export()
	var message string
	switch typed := exported.(type) {
	case string:
		message = typed
	case bool, int64, float64:
		message = fmt.Sprint(typed)
	default:
		message = "[复杂对象]"
	}
	if len(message) > 1024 {
		message = message[:1024] + "…"
	}
	return message
}
