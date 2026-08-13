package inspection

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path"
	"path/filepath"
	"strings"
)

const maximumConfigurationBytes = 2 * 1024 * 1024

type Policy struct {
	Enabled             bool     `json:"enabled"`
	IncludedDomains     []string `json:"includedDomains"`
	ExcludedDomains     []string `json:"excludedDomains"`
	CaptureBodies       bool     `json:"captureBodies"`
	BlockQUIC           bool     `json:"blockQUIC"`
	MaximumBodyBytes    int      `json:"maximumBodyBytes"`
	MaximumStorageBytes int64    `json:"maximumStorageBytes"`
}

type RuntimeConfiguration struct {
	Policy           Policy               `json:"policy"`
	Rewrite          RewriteConfiguration `json:"rewrite"`
	CACertificateDER []byte               `json:"caCertificateDER"`
	CAPrivateKeyDER  []byte               `json:"caPrivateKeyDER"`
	StorageDirectory string               `json:"storageDirectory"`
}

func parseConfiguration(data []byte) (RuntimeConfiguration, *x509.Certificate, *ecdsa.PrivateKey, error) {
	if len(data) == 0 || len(data) > maximumConfigurationBytes {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密配置大小无效")
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	var configuration RuntimeConfiguration
	if err := decoder.Decode(&configuration); err != nil {
		return RuntimeConfiguration{}, nil, nil, fmt.Errorf("解析 HTTPS 解密配置：%w", err)
	}
	if decoder.Decode(&struct{}{}) != io.EOF {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密配置包含多余内容")
	}
	configuration.Policy.normalize()
	configuration.Rewrite.normalize()
	if !filepath.IsAbs(configuration.StorageDirectory) {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密会话目录必须是绝对路径")
	}
	if err := os.MkdirAll(configuration.StorageDirectory, 0o700); err != nil {
		return RuntimeConfiguration{}, nil, nil, fmt.Errorf("创建 HTTPS 解密会话目录：%w", err)
	}
	if !configuration.Policy.Enabled && !configuration.Rewrite.requiresCertificateAuthority() {
		return configuration, nil, nil, nil
	}
	certificate, err := x509.ParseCertificate(configuration.CACertificateDER)
	if err != nil {
		return RuntimeConfiguration{}, nil, nil, fmt.Errorf("解析 HTTPS 解密根证书：%w", err)
	}
	if !certificate.IsCA {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密证书不是 CA")
	}
	privateKey, err := x509.ParseECPrivateKey(configuration.CAPrivateKeyDER)
	if err != nil {
		return RuntimeConfiguration{}, nil, nil, fmt.Errorf("解析 HTTPS 解密私钥：%w", err)
	}
	publicKey, ok := certificate.PublicKey.(*ecdsa.PublicKey)
	if !ok || publicKey.Curve != elliptic.P256() || privateKey.Curve != elliptic.P256() {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密 CA 必须使用 P-256")
	}
	if publicKey.X.Cmp(privateKey.PublicKey.X) != 0 || publicKey.Y.Cmp(privateKey.PublicKey.Y) != 0 {
		return RuntimeConfiguration{}, nil, nil, errors.New("HTTPS 解密证书与私钥不匹配")
	}
	return configuration, certificate, privateKey, nil
}

func (p *Policy) normalize() {
	p.IncludedDomains = normalizePatterns(p.IncludedDomains)
	p.ExcludedDomains = normalizePatterns(p.ExcludedDomains)
	p.MaximumBodyBytes = min(max(p.MaximumBodyBytes, 0), 1024*1024)
	p.MaximumStorageBytes = min(max(p.MaximumStorageBytes, 1024*1024), 128*1024*1024)
}

func (p Policy) Matches(host string) bool {
	if !p.Enabled {
		return false
	}
	host = normalizeHost(host)
	if host == "" {
		return false
	}
	for _, pattern := range p.ExcludedDomains {
		if matchDomain(host, pattern) {
			return false
		}
	}
	for _, pattern := range p.IncludedDomains {
		if matchDomain(host, pattern) {
			return true
		}
	}
	return false
}

func normalizePatterns(patterns []string) []string {
	seen := make(map[string]struct{}, len(patterns))
	result := make([]string, 0, len(patterns))
	for _, pattern := range patterns {
		pattern = strings.ToLower(strings.TrimSpace(pattern))
		pattern = strings.TrimRight(pattern, ".")
		if pattern == "" {
			continue
		}
		if _, exists := seen[pattern]; exists {
			continue
		}
		seen[pattern] = struct{}{}
		result = append(result, pattern)
	}
	return result
}

func normalizeHost(host string) string {
	host = strings.TrimSpace(strings.ToLower(host))
	host = strings.Trim(host, ".")
	if parsedHost, _, err := net.SplitHostPort(host); err == nil {
		host = strings.Trim(parsedHost, "[]")
	}
	return host
}

func matchDomain(host string, pattern string) bool {
	switch {
	case pattern == "*":
		return true
	case strings.ContainsAny(pattern, "*?"):
		matched, err := path.Match(pattern, host)
		return err == nil && matched
	case strings.HasPrefix(pattern, "*."):
		return strings.HasSuffix(host, pattern[1:]) && host != pattern[2:]
	case strings.HasPrefix(pattern, "."):
		suffix := pattern[1:]
		return host == suffix || strings.HasSuffix(host, pattern)
	default:
		return host == pattern
	}
}
