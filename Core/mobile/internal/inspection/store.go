package inspection

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const maximumSegmentBytes int64 = 256 * 1024

type Session struct {
	ID                    string              `json:"id"`
	StartedAt             time.Time           `json:"startedAt"`
	CompletedAt           time.Time           `json:"completedAt"`
	Method                string              `json:"method"`
	Scheme                string              `json:"scheme"`
	Host                  string              `json:"host"`
	Path                  string              `json:"path"`
	StatusCode            *int                `json:"statusCode,omitempty"`
	Protocol              string              `json:"protocol"`
	RequestBytes          int64               `json:"requestBytes"`
	ResponseBytes         int64               `json:"responseBytes"`
	DurationMilliseconds  int64               `json:"durationMilliseconds"`
	Error                 string              `json:"error,omitempty"`
	RequestHeaders        map[string][]string `json:"requestHeaders,omitempty"`
	ResponseHeaders       map[string][]string `json:"responseHeaders,omitempty"`
	RequestBodyFile       string              `json:"requestBodyFile,omitempty"`
	ResponseBodyFile      string              `json:"responseBodyFile,omitempty"`
	RequestBodyTruncated  bool                `json:"requestBodyTruncated"`
	ResponseBodyTruncated bool                `json:"responseBodyTruncated"`
	RewriteRules          []string            `json:"rewriteRules,omitempty"`
	RewriteNotes          []string            `json:"rewriteNotes,omitempty"`
	RewriteError          string              `json:"rewriteError,omitempty"`
}

type SessionsPage struct {
	Total    int       `json:"total"`
	Offset   int       `json:"offset"`
	Sessions []Session `json:"sessions"`
}

type sessionStore struct {
	directory    string
	maximumBytes int64
	mutex        sync.Mutex
	segment      int
}

func newSessionStore(directory string, maximumBytes int64) (*sessionStore, error) {
	if err := os.MkdirAll(filepath.Join(directory, "bodies"), 0o700); err != nil {
		return nil, err
	}
	store := &sessionStore{directory: directory, maximumBytes: maximumBytes, segment: 1}
	segments, err := store.segmentFiles()
	if err != nil {
		return nil, err
	}
	if len(segments) > 0 {
		_, _ = fmt.Sscanf(filepath.Base(segments[len(segments)-1]), "sessions-%06d.jsonl", &store.segment)
	}
	return store, nil
}

func (s *sessionStore) Append(session Session) error {
	s.mutex.Lock()
	defer s.mutex.Unlock()
	data, err := json.Marshal(session)
	if err != nil {
		return err
	}
	path := s.segmentPath(s.segment)
	if info, statError := os.Stat(path); statError == nil && info.Size()+int64(len(data))+1 > maximumSegmentBytes {
		s.segment++
		path = s.segmentPath(s.segment)
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	_, writeError := file.Write(append(data, '\n'))
	closeError := file.Close()
	if writeError != nil {
		return writeError
	}
	if closeError != nil {
		return closeError
	}
	return s.enforceLimit()
}

func (s *sessionStore) Page(offset int, limit int) (SessionsPage, error) {
	s.mutex.Lock()
	defer s.mutex.Unlock()
	offset = max(offset, 0)
	limit = min(max(limit, 1), 200)
	segments, err := s.segmentFiles()
	if err != nil {
		return SessionsPage{}, err
	}
	total := 0
	page := make([]Session, 0, limit)
	for segmentIndex := len(segments) - 1; segmentIndex >= 0; segmentIndex-- {
		data, readError := os.ReadFile(segments[segmentIndex])
		if readError != nil {
			return SessionsPage{}, readError
		}
		lines := bytes.Split(data, []byte{'\n'})
		for lineIndex := len(lines) - 1; lineIndex >= 0; lineIndex-- {
			line := bytes.TrimSpace(lines[lineIndex])
			if len(line) == 0 {
				continue
			}
			var session Session
			if json.Unmarshal(line, &session) != nil {
				continue
			}
			if total >= offset && len(page) < limit {
				page = append(page, session)
			}
			total++
		}
	}
	return SessionsPage{Total: total, Offset: min(offset, total), Sessions: page}, nil
}

func (s *sessionStore) Clear() error {
	s.mutex.Lock()
	defer s.mutex.Unlock()
	entries, err := os.ReadDir(s.directory)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if err := os.RemoveAll(filepath.Join(s.directory, entry.Name())); err != nil {
			return err
		}
	}
	s.segment = 1
	return os.MkdirAll(filepath.Join(s.directory, "bodies"), 0o700)
}

func (s *sessionStore) NewBodyCapture(id string, kind string, limit int) (*bodyCapture, error) {
	if limit <= 0 {
		return nil, nil
	}
	relativePath := filepath.Join("bodies", id+"-"+kind+".body")
	file, err := os.OpenFile(filepath.Join(s.directory, relativePath), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return nil, err
	}
	return &bodyCapture{file: file, relativePath: relativePath, maximumBytes: int64(limit)}, nil
}

func (s *sessionStore) segmentFiles() ([]string, error) {
	entries, err := os.ReadDir(s.directory)
	if err != nil {
		return nil, err
	}
	files := make([]string, 0)
	for _, entry := range entries {
		if !entry.IsDir() && strings.HasPrefix(entry.Name(), "sessions-") && strings.HasSuffix(entry.Name(), ".jsonl") {
			files = append(files, filepath.Join(s.directory, entry.Name()))
		}
	}
	sort.Strings(files)
	return files, nil
}

func (s *sessionStore) segmentPath(number int) string {
	return filepath.Join(s.directory, fmt.Sprintf("sessions-%06d.jsonl", number))
}

func (s *sessionStore) enforceLimit() error {
	entries, err := os.ReadDir(s.directory)
	if err != nil {
		return err
	}
	var total int64
	for _, entry := range entries {
		if entry.IsDir() {
			children, childError := os.ReadDir(filepath.Join(s.directory, entry.Name()))
			if childError != nil {
				return childError
			}
			for _, child := range children {
				if info, infoError := child.Info(); infoError == nil {
					total += info.Size()
				}
			}
		} else if info, infoError := entry.Info(); infoError == nil {
			total += info.Size()
		}
	}
	if total <= s.maximumBytes {
		return nil
	}
	segments, err := s.segmentFiles()
	if err != nil {
		return err
	}
	for total > s.maximumBytes && len(segments) > 1 {
		removedBytes, removeError := s.removeSegment(segments[0])
		if removeError != nil {
			return removeError
		}
		total -= removedBytes
		segments = segments[1:]
	}
	if total > s.maximumBytes && len(segments) == 1 {
		_, err = s.pruneSegment(segments[0], total-s.maximumBytes)
	}
	return err
}

func (s *sessionStore) pruneSegment(path string, bytesToFree int64) (int64, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	lines := bytes.Split(data, []byte{'\n'})
	firstRetained := 0
	var removed int64
	for firstRetained < len(lines) && removed < bytesToFree {
		line := bytes.TrimSpace(lines[firstRetained])
		firstRetained++
		if len(line) == 0 {
			continue
		}
		removed += int64(len(lines[firstRetained-1]) + 1)
		var session Session
		if json.Unmarshal(line, &session) != nil {
			continue
		}
		for _, relative := range []string{session.RequestBodyFile, session.ResponseBodyFile} {
			if relative == "" {
				continue
			}
			bodyPath := filepath.Join(s.directory, relative)
			if info, statError := os.Stat(bodyPath); statError == nil {
				removed += info.Size()
			}
			_ = os.Remove(bodyPath)
		}
	}
	remaining := bytes.Join(lines[firstRetained:], []byte{'\n'})
	temporary, err := os.CreateTemp(s.directory, ".sessions-prune-*")
	if err != nil {
		return removed, err
	}
	temporaryPath := temporary.Name()
	defer os.Remove(temporaryPath)
	if err := temporary.Chmod(0o600); err != nil {
		_ = temporary.Close()
		return removed, err
	}
	if _, err := temporary.Write(remaining); err != nil {
		_ = temporary.Close()
		return removed, err
	}
	if err := temporary.Close(); err != nil {
		return removed, err
	}
	return removed, os.Rename(temporaryPath, path)
}

func (s *sessionStore) removeSegment(path string) (int64, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	var removed int64 = int64(len(data))
	for _, line := range bytes.Split(data, []byte{'\n'}) {
		var session Session
		if json.Unmarshal(line, &session) != nil {
			continue
		}
		for _, relative := range []string{session.RequestBodyFile, session.ResponseBodyFile} {
			if relative == "" {
				continue
			}
			path := filepath.Join(s.directory, relative)
			if info, statError := os.Stat(path); statError == nil {
				removed += info.Size()
			}
			_ = os.Remove(path)
		}
	}
	return removed, os.Remove(path)
}

type bodyCapture struct {
	file         *os.File
	relativePath string
	maximumBytes int64
	written      int64
	truncated    bool
}

func (c *bodyCapture) Write(data []byte) (int, error) {
	originalLength := len(data)
	remaining := c.maximumBytes - c.written
	if remaining <= 0 {
		c.truncated = c.truncated || originalLength > 0
		return originalLength, nil
	}
	toWrite := data
	if int64(len(toWrite)) > remaining {
		toWrite = toWrite[:remaining]
		c.truncated = true
	}
	count, err := c.file.Write(toWrite)
	c.written += int64(count)
	if err != nil {
		return originalLength, nil
	}
	return originalLength, nil
}

func (c *bodyCapture) Close() (string, bool) {
	_ = c.file.Close()
	if c.written == 0 {
		_ = os.Remove(c.file.Name())
		return "", c.truncated
	}
	return c.relativePath, c.truncated
}

func redactedHeaders(headers http.Header) map[string][]string {
	const maximumHeaders = 128
	result := make(map[string][]string, min(len(headers), maximumHeaders))
	keys := make([]string, 0, len(headers))
	for key := range headers {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys[:min(len(keys), maximumHeaders)] {
		canonical := http.CanonicalHeaderKey(key)
		if isSensitiveHeader(canonical) {
			result[canonical] = []string{"<已隐藏>"}
			continue
		}
		values := headers.Values(key)
		bounded := make([]string, 0, min(len(values), 4))
		for _, value := range values[:min(len(values), 4)] {
			if len(value) > 4096 {
				value = value[:4096] + "…"
			}
			bounded = append(bounded, value)
		}
		result[canonical] = bounded
	}
	return result
}

func isSensitiveHeader(header string) bool {
	switch strings.ToLower(header) {
	case "authorization", "proxy-authorization", "cookie", "set-cookie":
		return true
	default:
		return false
	}
}
