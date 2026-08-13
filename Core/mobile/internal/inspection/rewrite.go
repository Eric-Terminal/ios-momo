package inspection

import (
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"

	"github.com/dop251/goja"
	"golang.org/x/net/http/httpguts"
)

const (
	maximumRewriteGroups       = 64
	maximumRewriteRules        = 512
	maximumRewriteRegexBytes   = 4 * 1024
	maximumRewriteScriptBytes  = 128 * 1024
	maximumRewriteScriptsBytes = 512 * 1024
	maximumMockBytes           = 1024 * 1024
	maximumMocksBytes          = 4 * 1024 * 1024
	maximumRewriteURLBytes     = 64 * 1024
	maximumRewriteHeaderBytes  = 64 * 1024
	maximumRewriteHeaders      = 128
)

type RewriteConfiguration struct {
	Groups                    []RewriteGroup `json:"groups"`
	MaximumBodyBytes          int            `json:"maximumBodyBytes"`
	TotalBufferBytes          int64          `json:"totalBufferBytes"`
	ScriptTimeoutMilliseconds int            `json:"scriptTimeoutMilliseconds"`
}

type RewriteGroup struct {
	ID              string        `json:"id"`
	Name            string        `json:"name"`
	Enabled         bool          `json:"enabled"`
	IncludedDomains []string      `json:"includedDomains"`
	ExcludedDomains []string      `json:"excludedDomains"`
	Rules           []RewriteRule `json:"rules"`
}

type RewriteRule struct {
	ID               string               `json:"id"`
	Name             string               `json:"name"`
	Enabled          bool                 `json:"enabled"`
	Kind             RewriteRuleKind      `json:"kind"`
	URLPattern       string               `json:"urlPattern"`
	Operation        string               `json:"operation,omitempty"`
	Target           string               `json:"target,omitempty"`
	Value            string               `json:"value,omitempty"`
	Replacement      string               `json:"replacement,omitempty"`
	Replacements     []RewriteReplacement `json:"replacements"`
	StatusCode       int                  `json:"statusCode,omitempty"`
	Headers          map[string]string    `json:"headers"`
	BodyBase64       string               `json:"bodyBase64,omitempty"`
	Script           string               `json:"script,omitempty"`
	RequiresBody     bool                 `json:"requiresBody"`
	MaximumBodyBytes int                  `json:"maximumBodyBytes"`
	Argument         string               `json:"argument,omitempty"`
}

type RewriteReplacement struct {
	Pattern     string `json:"pattern"`
	Replacement string `json:"replacement"`
}

type RewriteRuleKind string

const (
	rewriteURL            RewriteRuleKind = "url"
	rewriteRequestHeader  RewriteRuleKind = "requestHeader"
	rewriteResponseHeader RewriteRuleKind = "responseHeader"
	rewriteRequestBody    RewriteRuleKind = "requestBody"
	rewriteResponseBody   RewriteRuleKind = "responseBody"
	rewriteMock           RewriteRuleKind = "mock"
	rewriteRequestScript  RewriteRuleKind = "requestScript"
	rewriteResponseScript RewriteRuleKind = "responseScript"
)

type compiledRewriteEngine struct {
	groups        []compiledRewriteGroup
	maximumBody   int
	budget        *rewriteBodyBudget
	scriptTimeout int
	scriptGate    chan struct{}
	groupCount    int
	ruleCount     int
}

type compiledRewriteGroup struct {
	ID              string
	Name            string
	IncludedDomains []string
	ExcludedDomains []string
	Rules           []compiledRewriteRule
}

type compiledRewriteRule struct {
	RewriteRule
	urlExpression   *regexp.Regexp
	valueExpression *regexp.Regexp
	replacements    []compiledReplacement
	mockBody        []byte
	scriptProgram   *goja.Program
}

type compiledReplacement struct {
	expression  *regexp.Regexp
	replacement string
}

type rewriteTrace struct {
	Rules []string
	Notes []string
	Error string
}

type rewriteLocalResponse struct {
	StatusCode int
	Headers    http.Header
	Body       []byte
}

type rewriteBodyBudget struct {
	limit int64
	used  atomic.Int64
}

func (c *RewriteConfiguration) normalize() {
	if c.MaximumBodyBytes == 0 {
		c.MaximumBodyBytes = 128 * 1024
	}
	c.MaximumBodyBytes = min(max(c.MaximumBodyBytes, 1024), 1024*1024)
	if c.TotalBufferBytes == 0 {
		c.TotalBufferBytes = 2 * 1024 * 1024
	}
	c.TotalBufferBytes = min(max(c.TotalBufferBytes, 128*1024), 4*1024*1024)
	c.TotalBufferBytes = max(c.TotalBufferBytes, int64(2*(c.MaximumBodyBytes+1)))
	if c.ScriptTimeoutMilliseconds == 0 {
		c.ScriptTimeoutMilliseconds = 100
	}
	c.ScriptTimeoutMilliseconds = min(max(c.ScriptTimeoutMilliseconds, 10), 1000)
	for index := range c.Groups {
		c.Groups[index].IncludedDomains = normalizePatterns(c.Groups[index].IncludedDomains)
		c.Groups[index].ExcludedDomains = normalizePatterns(c.Groups[index].ExcludedDomains)
	}
}

func (c RewriteConfiguration) requiresCertificateAuthority() bool {
	for _, group := range c.Groups {
		if group.Enabled && len(group.IncludedDomains) > 0 && hasEnabledRewriteRules(group.Rules) {
			return true
		}
	}
	return false
}

func hasEnabledRewriteRules(rules []RewriteRule) bool {
	for _, rule := range rules {
		if rule.Enabled {
			return true
		}
	}
	return false
}

func newCompiledRewriteEngine(configuration RewriteConfiguration) (*compiledRewriteEngine, error) {
	configuration.normalize()
	if len(configuration.Groups) > maximumRewriteGroups {
		return nil, fmt.Errorf("重写组超过 %d 个", maximumRewriteGroups)
	}
	engine := &compiledRewriteEngine{
		maximumBody:   configuration.MaximumBodyBytes,
		budget:        &rewriteBodyBudget{limit: configuration.TotalBufferBytes},
		scriptTimeout: configuration.ScriptTimeoutMilliseconds,
		scriptGate:    make(chan struct{}, 1),
	}
	seenGroups := make(map[string]struct{}, len(configuration.Groups))
	seenRules := make(map[string]struct{})
	var scriptBytes int
	var mockBytes int
	for _, sourceGroup := range configuration.Groups {
		if !sourceGroup.Enabled {
			continue
		}
		if sourceGroup.ID == "" || sourceGroup.Name == "" {
			return nil, errors.New("重写组必须包含标识和名称")
		}
		if _, exists := seenGroups[sourceGroup.ID]; exists {
			return nil, fmt.Errorf("重写组标识重复：%s", sourceGroup.ID)
		}
		seenGroups[sourceGroup.ID] = struct{}{}
		for _, pattern := range append(slices.Clone(sourceGroup.IncludedDomains), sourceGroup.ExcludedDomains...) {
			if len(pattern) > 512 {
				return nil, fmt.Errorf("重写组 %s 的域名模式超过 512 字节", sourceGroup.Name)
			}
			if strings.ContainsAny(pattern, "*?") {
				if _, err := path.Match(pattern, "example.com"); err != nil {
					return nil, fmt.Errorf("重写组 %s 的域名模式无效：%w", sourceGroup.Name, err)
				}
			}
		}
		group := compiledRewriteGroup{
			ID:              sourceGroup.ID,
			Name:            sourceGroup.Name,
			IncludedDomains: normalizePatterns(sourceGroup.IncludedDomains),
			ExcludedDomains: normalizePatterns(sourceGroup.ExcludedDomains),
		}
		for _, sourceRule := range sourceGroup.Rules {
			if !sourceRule.Enabled {
				continue
			}
			engine.ruleCount++
			if engine.ruleCount > maximumRewriteRules {
				return nil, fmt.Errorf("重写规则超过 %d 条", maximumRewriteRules)
			}
			if sourceRule.ID == "" || sourceRule.Name == "" {
				return nil, errors.New("重写规则必须包含标识和名称")
			}
			if _, exists := seenRules[sourceRule.ID]; exists {
				return nil, fmt.Errorf("重写规则标识重复：%s", sourceRule.ID)
			}
			seenRules[sourceRule.ID] = struct{}{}
			compiled, err := compileRewriteRule(sourceRule, engine.maximumBody)
			if err != nil {
				return nil, fmt.Errorf("编译重写规则 %s：%w", sourceRule.Name, err)
			}
			scriptBytes += len(sourceRule.Script)
			mockBytes += len(compiled.mockBody)
			if scriptBytes > maximumRewriteScriptsBytes {
				return nil, errors.New("全部重写脚本超过 512 KiB")
			}
			if mockBytes > maximumMocksBytes {
				return nil, errors.New("全部 Mock 正文超过 4 MiB")
			}
			group.Rules = append(group.Rules, compiled)
		}
		if len(group.Rules) > 0 {
			engine.groups = append(engine.groups, group)
		}
	}
	engine.groupCount = len(engine.groups)
	return engine, nil
}

func compileRewriteRule(rule RewriteRule, maximumBody int) (compiledRewriteRule, error) {
	if len(rule.URLPattern) == 0 || len(rule.URLPattern) > maximumRewriteRegexBytes {
		return compiledRewriteRule{}, errors.New("URL 正则大小无效")
	}
	urlExpression, err := regexp.Compile(rule.URLPattern)
	if err != nil {
		return compiledRewriteRule{}, fmt.Errorf("URL 正则无效：%w", err)
	}
	compiled := compiledRewriteRule{RewriteRule: rule, urlExpression: urlExpression}
	compiled.MaximumBodyBytes = min(max(rule.MaximumBodyBytes, 1024), maximumBody)
	switch rule.Kind {
	case rewriteURL:
		if !slices.Contains([]string{"header", "302", "307", "reject"}, rule.Operation) {
			return compiledRewriteRule{}, fmt.Errorf("URL 操作无效：%s", rule.Operation)
		}
		if len(rule.Replacement) > maximumRewriteURLBytes {
			return compiledRewriteRule{}, errors.New("URL 替换值超过 64 KiB")
		}
	case rewriteRequestHeader, rewriteResponseHeader:
		if len(rule.Target) > 256 || !httpguts.ValidHeaderFieldName(rule.Target) {
			return compiledRewriteRule{}, errors.New("Header 字段名无效或过长")
		}
		if !slices.Contains([]string{"header-add", "header-del", "header-replace", "header-replace-regex"}, rule.Operation) {
			return compiledRewriteRule{}, fmt.Errorf("Header 操作无效：%s", rule.Operation)
		}
		if rule.Operation == "header-replace-regex" {
			if len(rule.Value) > maximumRewriteRegexBytes || len(rule.Replacement) > maximumRewriteHeaderBytes {
				return compiledRewriteRule{}, errors.New("Header 正则或替换值过长")
			}
			compiled.valueExpression, err = regexp.Compile(rule.Value)
			if err != nil {
				return compiledRewriteRule{}, fmt.Errorf("Header 值正则无效：%w", err)
			}
		} else if rule.Operation != "header-del" &&
			(len(rule.Value) > maximumRewriteHeaderBytes || !httpguts.ValidHeaderFieldValue(rule.Value)) {
			return compiledRewriteRule{}, errors.New("Header 值无效或超过 64 KiB")
		}
	case rewriteRequestBody, rewriteResponseBody:
		if len(rule.Replacements) == 0 {
			return compiledRewriteRule{}, errors.New("正文重写没有替换项")
		}
		for _, replacement := range rule.Replacements {
			if len(replacement.Pattern) > maximumRewriteRegexBytes || len(replacement.Replacement) > 64*1024 {
				return compiledRewriteRule{}, errors.New("正文正则超过 4 KiB 或替换文本超过 64 KiB")
			}
			expression, compileError := regexp.Compile(replacement.Pattern)
			if compileError != nil {
				return compiledRewriteRule{}, fmt.Errorf("正文正则无效：%w", compileError)
			}
			compiled.replacements = append(compiled.replacements, compiledReplacement{
				expression: expression, replacement: replacement.Replacement,
			})
		}
	case rewriteMock:
		if rule.StatusCode < 100 || rule.StatusCode > 599 {
			return compiledRewriteRule{}, errors.New("Mock 状态码必须在 100...599")
		}
		compiled.mockBody, err = base64.StdEncoding.DecodeString(rule.BodyBase64)
		if err != nil || len(compiled.mockBody) > maximumMockBytes {
			return compiledRewriteRule{}, errors.New("Mock 正文 Base64 无效或超过 1 MiB")
		}
		if err = validateRewriteHeaders(rule.Headers); err != nil {
			return compiledRewriteRule{}, fmt.Errorf("Mock Header 无效：%w", err)
		}
	case rewriteRequestScript, rewriteResponseScript:
		if len(rule.Script) == 0 || len(rule.Script) > maximumRewriteScriptBytes {
			return compiledRewriteRule{}, errors.New("JavaScript 为空或超过 128 KiB")
		}
		compiled.scriptProgram, err = goja.Compile(rule.Name, rule.Script, false)
		if err != nil {
			return compiledRewriteRule{}, fmt.Errorf("JavaScript 语法无效：%w", err)
		}
	default:
		return compiledRewriteRule{}, fmt.Errorf("未知重写类型：%s", rule.Kind)
	}
	return compiled, nil
}

func validateRewriteHeaders(headers map[string]string) error {
	if len(headers) > maximumRewriteHeaders {
		return fmt.Errorf("字段超过 %d 个", maximumRewriteHeaders)
	}
	total := 0
	for key, value := range headers {
		if len(key) > 256 || !httpguts.ValidHeaderFieldName(key) {
			return fmt.Errorf("字段名 %q 无效或过长", key)
		}
		if !httpguts.ValidHeaderFieldValue(value) {
			return fmt.Errorf("字段 %s 的值无效", key)
		}
		total += len(key) + len(value)
		if total > maximumRewriteHeaderBytes {
			return errors.New("全部字段超过 64 KiB")
		}
	}
	return nil
}

func (r *compiledRewriteEngine) Enabled() bool {
	return r != nil && r.ruleCount > 0
}

func (r *compiledRewriteEngine) MatchesTLSHost(host string) bool {
	if r == nil {
		return false
	}
	host = normalizeHost(host)
	for _, group := range r.groups {
		if matchesGroupHost(group, host) {
			return true
		}
	}
	return false
}

func matchesGroupHost(group compiledRewriteGroup, host string) bool {
	for _, pattern := range group.ExcludedDomains {
		if matchDomain(host, pattern) {
			return false
		}
	}
	for _, pattern := range group.IncludedDomains {
		if matchDomain(host, pattern) {
			return true
		}
	}
	return false
}

func (r *compiledRewriteEngine) applyURL(request *http.Request, trace *rewriteTrace) *rewriteLocalResponse {
	for groupIndex := range r.groups {
		group := &r.groups[groupIndex]
		for ruleIndex := range group.Rules {
			rule := &group.Rules[ruleIndex]
			if rule.Kind != rewriteURL || !rule.matchesURL(request.URL.String()) {
				continue
			}
			rewritten, ok := boundedRegexReplace(
				rule.urlExpression, []byte(request.URL.String()), rule.Replacement,
				maximumRewriteURLBytes,
			)
			if !ok {
				trace.note(rule.Name + ": URL 重写结果超过 64 KiB，已跳过")
				continue
			}
			replacement := string(rewritten)
			switch rule.Operation {
			case "header":
				parsed, err := url.Parse(replacement)
				if err != nil || parsed.Scheme == "" || parsed.Host == "" {
					trace.setError(fmt.Sprintf("%s 产生了无效 URL", rule.Name))
					continue
				}
				request.URL = parsed
				request.Host = parsed.Host
				trace.applied(group.Name, rule.Name)
			case "302", "307":
				status, _ := strconv.Atoi(rule.Operation)
				trace.applied(group.Name, rule.Name)
				return &rewriteLocalResponse{
					StatusCode: status,
					Headers:    http.Header{"Location": []string{replacement}},
				}
			case "reject":
				trace.applied(group.Name, rule.Name)
				return &rewriteLocalResponse{
					StatusCode: http.StatusForbidden,
					Headers:    http.Header{"Content-Type": []string{"text/plain; charset=utf-8"}},
					Body:       []byte("请求已被本机重写规则拒绝。\n"),
				}
			}
		}
	}
	return nil
}

func (r *compiledRewriteEngine) applyHeaders(
	kind RewriteRuleKind,
	requestURL string,
	headers http.Header,
	request *http.Request,
	trace *rewriteTrace,
) {
	for groupIndex := range r.groups {
		group := &r.groups[groupIndex]
		for ruleIndex := range group.Rules {
			rule := &group.Rules[ruleIndex]
			if rule.Kind != kind || !rule.matchesURL(requestURL) {
				continue
			}
			key := http.CanonicalHeaderKey(rule.Target)
			switch rule.Operation {
			case "header-add":
				headers.Add(key, rule.Value)
			case "header-del":
				headers.Del(key)
			case "header-replace":
				if _, exists := headers[key]; exists {
					headers.Set(key, rule.Value)
				}
			case "header-replace-regex":
				values := headers.Values(key)
				if len(values) > 0 {
					headers.Del(key)
					for _, value := range values {
						updated, ok := boundedRegexReplace(
							rule.valueExpression, []byte(value), rule.Replacement,
							maximumRewriteHeaderBytes,
						)
						if !ok {
							trace.note(rule.Name + ": Header 重写结果超过 64 KiB，已保留原值")
							headers.Add(key, value)
							continue
						}
						headers.Add(key, string(updated))
					}
				}
			}
			if request != nil && strings.EqualFold(key, "Host") {
				request.Host = headers.Get(key)
				request.URL.Host = request.Host
			}
			trace.applied(group.Name, rule.Name)
		}
	}
}

func (r *compiledRewriteEngine) mockResponse(requestURL string, trace *rewriteTrace) *rewriteLocalResponse {
	for groupIndex := range r.groups {
		group := &r.groups[groupIndex]
		for ruleIndex := range group.Rules {
			rule := &group.Rules[ruleIndex]
			if rule.Kind != rewriteMock || !rule.matchesURL(requestURL) {
				continue
			}
			headers := make(http.Header, len(rule.Headers))
			for key, value := range rule.Headers {
				headers.Set(key, value)
			}
			trace.applied(group.Name, rule.Name)
			return &rewriteLocalResponse{StatusCode: rule.StatusCode, Headers: headers, Body: rule.mockBody}
		}
	}
	return nil
}

func (r *compiledRewriteEngine) bodyRules(kind RewriteRuleKind, requestURL string) []ruleReference {
	var result []ruleReference
	for groupIndex := range r.groups {
		for ruleIndex := range r.groups[groupIndex].Rules {
			rule := &r.groups[groupIndex].Rules[ruleIndex]
			if rule.Kind == kind && rule.matchesURL(requestURL) {
				result = append(result, ruleReference{group: &r.groups[groupIndex], rule: rule})
			}
		}
	}
	return result
}

func (r *compiledRewriteEngine) scriptRule(kind RewriteRuleKind, requestURL string) *ruleReference {
	for groupIndex := range r.groups {
		for ruleIndex := range r.groups[groupIndex].Rules {
			rule := &r.groups[groupIndex].Rules[ruleIndex]
			if rule.Kind == kind && rule.matchesURL(requestURL) {
				return &ruleReference{group: &r.groups[groupIndex], rule: rule}
			}
		}
	}
	return nil
}

func (r *compiledRewriteEngine) applyBodyRules(
	rules []ruleReference,
	body []byte,
	trace *rewriteTrace,
) []byte {
	for _, reference := range rules {
		for _, replacement := range reference.rule.replacements {
			updated, ok := boundedRegexReplace(
				replacement.expression, body, replacement.replacement, r.maximumBody,
			)
			if !ok {
				trace.note(reference.rule.Name + ": 重写结果超过正文上限，已跳过该规则")
				continue
			}
			body = updated
		}
		trace.applied(reference.group.Name, reference.rule.Name)
	}
	return body
}

func boundedRegexReplace(
	expression *regexp.Regexp,
	source []byte,
	template string,
	limit int,
) ([]byte, bool) {
	result := make([]byte, 0, min(len(source), limit))
	offset := 0
	replacements := 0
	for offset <= len(source) {
		match := expression.FindSubmatchIndex(source[offset:])
		if match == nil {
			if len(result)+len(source)-offset > limit {
				return nil, false
			}
			result = append(result, source[offset:]...)
			return result, true
		}
		absoluteStart := offset + match[0]
		if len(result)+absoluteStart-offset > limit {
			return nil, false
		}
		result = append(result, source[offset:absoluteStart]...)
		expandedMatch := make([]int, len(match))
		for index, position := range match {
			if position >= 0 {
				expandedMatch[index] = position + offset
			} else {
				expandedMatch[index] = -1
			}
		}
		result = expression.Expand(result, []byte(template), source, expandedMatch)
		if len(result) > limit {
			return nil, false
		}
		replacements++
		if replacements > 4096 {
			return nil, false
		}
		absoluteEnd := offset + match[1]
		if absoluteEnd == absoluteStart {
			if absoluteEnd >= len(source) {
				return result, true
			}
			result = append(result, source[absoluteEnd])
			if len(result) > limit {
				return nil, false
			}
			offset = absoluteEnd + 1
		} else {
			offset = absoluteEnd
		}
	}
	return result, true
}

type ruleReference struct {
	group *compiledRewriteGroup
	rule  *compiledRewriteRule
}

func (r *compiledRewriteRule) matchesURL(value string) bool {
	return r.urlExpression.MatchString(value)
}

func (r *rewriteBodyBudget) acquire(bytes int64) bool {
	if r == nil || bytes <= 0 || bytes > r.limit {
		return false
	}
	for {
		used := r.used.Load()
		if used+bytes > r.limit {
			return false
		}
		if r.used.CompareAndSwap(used, used+bytes) {
			return true
		}
	}
}

func (r *rewriteBodyBudget) release(bytes int64) {
	if r != nil && bytes > 0 {
		r.used.Add(-bytes)
	}
}

func (t *rewriteTrace) applied(group string, rule string) {
	value := group + " / " + rule
	if !slices.Contains(t.Rules, value) {
		t.Rules = append(t.Rules, value)
	}
}

func (t *rewriteTrace) note(message string) {
	if len(t.Notes) < 32 && !slices.Contains(t.Notes, message) {
		t.Notes = append(t.Notes, message)
	}
}

func (t *rewriteTrace) setError(message string) {
	if t.Error == "" {
		t.Error = message
	}
}
