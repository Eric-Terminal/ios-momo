package inspection

import (
	"encoding/binary"
	"errors"
	"io"
	"net"
	"time"
)

const maximumClientHelloBytes = 64 * 1024

type replayConn struct {
	net.Conn
	replay []byte
}

type detectedProtocol uint8

const (
	protocolUnknown detectedProtocol = iota
	protocolTLS
	protocolHTTP
)

func (c *replayConn) Read(buffer []byte) (int, error) {
	if len(c.replay) > 0 {
		count := copy(buffer, c.replay)
		c.replay = c.replay[count:]
		return count, nil
	}
	return c.Conn.Read(buffer)
}

func probeProtocol(connection net.Conn) (detectedProtocol, net.Conn) {
	_ = connection.SetReadDeadline(time.Now().Add(750 * time.Millisecond))
	defer connection.SetReadDeadline(time.Time{})
	prefix := make([]byte, 16)
	count, _ := io.ReadAtLeast(connection, prefix, 4)
	prefix = prefix[:count]
	replayed := &replayConn{Conn: connection, replay: prefix}
	if len(prefix) > 0 && prefix[0] == 22 {
		return protocolTLS, replayed
	}
	if looksLikeHTTPRequest(prefix) {
		return protocolHTTP, replayed
	}
	return protocolUnknown, replayed
}

func looksLikeHTTPRequest(prefix []byte) bool {
	for _, method := range []string{
		"GET ", "POST ", "PUT ", "PATCH ", "DELETE ", "HEAD ",
		"OPTIONS ", "CONNECT ", "TRACE ",
	} {
		if len(prefix) >= len(method) && string(prefix[:len(method)]) == method {
			return true
		}
	}
	return false
}

func captureClientHello(connection net.Conn) (string, net.Conn) {
	_ = connection.SetReadDeadline(time.Now().Add(750 * time.Millisecond))
	defer connection.SetReadDeadline(time.Time{})

	var captured []byte
	var handshake []byte
	for len(captured) < maximumClientHelloBytes {
		header := make([]byte, 5)
		count, err := io.ReadFull(connection, header)
		captured = append(captured, header[:count]...)
		if err != nil {
			return "", &replayConn{Conn: connection, replay: captured}
		}
		if header[0] != 22 {
			return "", &replayConn{Conn: connection, replay: captured}
		}
		recordLength := int(binary.BigEndian.Uint16(header[3:5]))
		if recordLength <= 0 || recordLength > 18*1024 || len(captured)+recordLength > maximumClientHelloBytes {
			return "", &replayConn{Conn: connection, replay: captured}
		}
		record := make([]byte, recordLength)
		count, err = io.ReadFull(connection, record)
		captured = append(captured, record[:count]...)
		handshake = append(handshake, record[:count]...)
		if err != nil {
			return "", &replayConn{Conn: connection, replay: captured}
		}
		if len(handshake) >= 4 {
			if handshake[0] != 1 {
				return "", &replayConn{Conn: connection, replay: captured}
			}
			helloLength := int(handshake[1])<<16 | int(handshake[2])<<8 | int(handshake[3])
			if helloLength+4 > maximumClientHelloBytes {
				return "", &replayConn{Conn: connection, replay: captured}
			}
			if len(handshake) >= helloLength+4 {
				host, _ := parseServerName(handshake[4 : helloLength+4])
				return normalizeHost(host), &replayConn{Conn: connection, replay: captured}
			}
		}
	}
	return "", &replayConn{Conn: connection, replay: captured}
}

func parseServerName(hello []byte) (string, error) {
	offset := 2 + 32
	if offset >= len(hello) {
		return "", errors.New("ClientHello 被截断")
	}
	sessionLength := int(hello[offset])
	offset += 1 + sessionLength
	if offset+2 > len(hello) {
		return "", errors.New("ClientHello 会话字段被截断")
	}
	cipherLength := int(binary.BigEndian.Uint16(hello[offset : offset+2]))
	offset += 2 + cipherLength
	if offset >= len(hello) {
		return "", errors.New("ClientHello 密码套件字段被截断")
	}
	compressionLength := int(hello[offset])
	offset += 1 + compressionLength
	if offset+2 > len(hello) {
		return "", errors.New("ClientHello 没有扩展")
	}
	extensionsLength := int(binary.BigEndian.Uint16(hello[offset : offset+2]))
	offset += 2
	end := offset + extensionsLength
	if end > len(hello) {
		return "", errors.New("ClientHello 扩展被截断")
	}
	for offset+4 <= end {
		extensionType := binary.BigEndian.Uint16(hello[offset : offset+2])
		extensionLength := int(binary.BigEndian.Uint16(hello[offset+2 : offset+4]))
		offset += 4
		if offset+extensionLength > end {
			return "", errors.New("ClientHello 单个扩展被截断")
		}
		if extensionType == 0 {
			return parseServerNameExtension(hello[offset : offset+extensionLength])
		}
		offset += extensionLength
	}
	return "", errors.New("ClientHello 没有 SNI")
}

func parseServerNameExtension(extension []byte) (string, error) {
	if len(extension) < 2 {
		return "", errors.New("SNI 扩展被截断")
	}
	offset := 2
	for offset+3 <= len(extension) {
		nameType := extension[offset]
		nameLength := int(binary.BigEndian.Uint16(extension[offset+1 : offset+3]))
		offset += 3
		if offset+nameLength > len(extension) {
			return "", errors.New("SNI 名称被截断")
		}
		if nameType == 0 {
			return string(extension[offset : offset+nameLength]), nil
		}
		offset += nameLength
	}
	return "", errors.New("SNI 扩展没有主机名")
}
