package main

/*
#include <stdint.h>
*/
import "C"

import (
	"fmt"
	"runtime/debug"
	"unsafe"

	"local/iosclash/mobile/internal/inspection"
	"local/iosclash/mobile/internal/mobilecore"
)

//export mh_core_create
func mh_core_create(
	configDirectory *C.char,
	configPath *C.char,
	memoryLimitBytes C.int64_t,
	gcPercent C.int32_t,
	outHandle *C.uint64_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) (result C.int32_t) {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if configDirectory == nil || configPath == nil || outHandle == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		handle, err := mobilecore.DefaultManager.Create(
			C.GoString(configDirectory),
			C.GoString(configPath),
			int64(memoryLimitBytes),
			int(gcPercent),
		)
		if err != nil {
			return err
		}
		*outHandle = C.uint64_t(handle)
		return nil
	})
}

//export mh_core_start
func mh_core_start(
	handle C.uint64_t,
	tunnelFileDescriptor C.int32_t,
	stack C.int32_t,
	dataPath C.int32_t,
	mtu C.uint32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.Start(
			uint64(handle),
			int(tunnelFileDescriptor),
			mobilecore.Stack(stack),
			mobilecore.DataPath(dataPath),
			uint32(mtu),
		)
	})
}

//export mh_core_configure_inspection
func mh_core_configure_inspection(
	handle C.uint64_t,
	configuration *C.uint8_t,
	configurationLength C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if configuration == nil || configurationLength <= 0 {
			return fmt.Errorf("%w：HTTPS 解密配置不能为空", mobilecore.ErrInvalidArgument)
		}
		data := C.GoBytes(unsafe.Pointer(configuration), C.int(configurationLength))
		defer clear(data)
		return mobilecore.DefaultManager.ConfigureInspection(uint64(handle), data)
	})
}

//export mh_core_reload
func mh_core_reload(
	handle C.uint64_t,
	configDirectory *C.char,
	configPath *C.char,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if configDirectory == nil || configPath == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		return mobilecore.DefaultManager.Reload(
			uint64(handle),
			C.GoString(configDirectory),
			C.GoString(configPath),
		)
	})
}

//export mh_core_stop
func mh_core_stop(handle C.uint64_t, errorBuffer *C.char, errorCapacity C.int32_t) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.Stop(uint64(handle))
	})
}

//export mh_core_destroy
func mh_core_destroy(handle C.uint64_t, errorBuffer *C.char, errorCapacity C.int32_t) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.Destroy(uint64(handle))
	})
}

//export mh_core_select_proxy
func mh_core_select_proxy(
	handle C.uint64_t,
	groupName *C.char,
	proxyName *C.char,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if groupName == nil || proxyName == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		return mobilecore.DefaultManager.SelectProxy(
			uint64(handle),
			C.GoString(groupName),
			C.GoString(proxyName),
		)
	})
}

//export mh_core_test_proxy
func mh_core_test_proxy(
	handle C.uint64_t,
	groupName *C.char,
	proxyName *C.char,
	testURL *C.char,
	timeoutMilliseconds C.int32_t,
	outDelay *C.uint16_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if groupName == nil || proxyName == nil || testURL == nil || outDelay == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		delay, err := mobilecore.DefaultManager.TestProxy(
			uint64(handle),
			C.GoString(groupName),
			C.GoString(proxyName),
			C.GoString(testURL),
			int(timeoutMilliseconds),
		)
		if err != nil {
			return err
		}
		*outDelay = C.uint16_t(delay)
		return nil
	})
}

//export mh_core_test_proxy_group
func mh_core_test_proxy_group(
	handle C.uint64_t,
	groupName *C.char,
	testURL *C.char,
	timeoutMilliseconds C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if groupName == nil || testURL == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		return mobilecore.DefaultManager.TestProxyGroup(
			uint64(handle),
			C.GoString(groupName),
			C.GoString(testURL),
			int(timeoutMilliseconds),
		)
	})
}

//export mh_core_close_connection
func mh_core_close_connection(
	handle C.uint64_t,
	connectionID *C.char,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if connectionID == nil {
			return fmt.Errorf("%w：C 指针不能为空", mobilecore.ErrInvalidArgument)
		}
		return mobilecore.DefaultManager.CloseConnection(uint64(handle), C.GoString(connectionID))
	})
}

//export mh_core_close_all_connections
func mh_core_close_all_connections(
	handle C.uint64_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.CloseAllConnections(uint64(handle))
	})
}

//export mh_core_set_mode
func mh_core_set_mode(
	handle C.uint64_t,
	mode C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.SetMode(
			uint64(handle),
			mobilecore.TunnelMode(mode),
		)
	})
}

//export mh_core_copy_snapshot
func mh_core_copy_snapshot(
	handle C.uint64_t,
	buffer *C.uint8_t,
	capacity C.int32_t,
	outLength *C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if outLength == nil || capacity < 0 {
			return fmt.Errorf("%w：快照缓冲区参数无效", mobilecore.ErrInvalidArgument)
		}
		data, err := mobilecore.DefaultManager.Snapshot(uint64(handle))
		if err != nil {
			return err
		}
		*outLength = C.int32_t(len(data))
		if int(capacity) < len(data) || buffer == nil {
			return bufferTooSmallError{required: len(data)}
		}
		copy(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(capacity)), data)
		return nil
	})
}

//export mh_core_copy_json
func mh_core_copy_json(
	handle C.uint64_t,
	section C.int32_t,
	offset C.int32_t,
	limit C.int32_t,
	buffer *C.uint8_t,
	capacity C.int32_t,
	outLength *C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		if outLength == nil || capacity < 0 {
			return fmt.Errorf("%w：JSON 缓冲区参数无效", mobilecore.ErrInvalidArgument)
		}
		data, err := mobilecore.DefaultManager.CopyJSON(
			uint64(handle),
			mobilecore.JSONSection(section),
			int(offset),
			int(limit),
		)
		if err != nil {
			return err
		}
		*outLength = C.int32_t(len(data))
		if int(capacity) < len(data) || buffer == nil {
			return bufferTooSmallError{required: len(data)}
		}
		copy(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(capacity)), data)
		return nil
	})
}

//export mh_core_trim_memory
func mh_core_trim_memory(handle C.uint64_t, errorBuffer *C.char, errorCapacity C.int32_t) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.TrimMemory(uint64(handle))
	})
}

//export mh_core_set_inspection_pressure
func mh_core_set_inspection_pressure(
	handle C.uint64_t,
	level C.int32_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.SetInspectionPressure(
			uint64(handle),
			inspection.PressureLevel(level),
		)
	})
}

//export mh_core_clear_inspection_sessions
func mh_core_clear_inspection_sessions(
	handle C.uint64_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.ClearInspectionSessions(uint64(handle))
	})
}

//export mh_core_set_memory_limit
func mh_core_set_memory_limit(
	handle C.uint64_t,
	memoryLimitBytes C.int64_t,
	errorBuffer *C.char,
	errorCapacity C.int32_t,
) C.int32_t {
	return bridgeCall(errorBuffer, errorCapacity, func() error {
		return mobilecore.DefaultManager.SetMemoryLimit(uint64(handle), int64(memoryLimitBytes))
	})
}

func bridgeCall(errorBuffer *C.char, errorCapacity C.int32_t, operation func() error) (result C.int32_t) {
	defer func() {
		if recovered := recover(); recovered != nil {
			writeError(errorBuffer, errorCapacity, fmt.Sprintf("Go panic：%v\n%s", recovered, debug.Stack()))
			result = C.int32_t(mobilecore.ResultPanic)
		}
	}()

	err := operation()
	if err == nil {
		writeError(errorBuffer, errorCapacity, "")
		return C.int32_t(mobilecore.ResultOK)
	}
	writeError(errorBuffer, errorCapacity, err.Error())
	if _, ok := err.(bufferTooSmallError); ok {
		return C.int32_t(mobilecore.ResultBufferTooSmall)
	}
	return C.int32_t(mobilecore.CodeForError(err))
}

func writeError(buffer *C.char, capacity C.int32_t, message string) {
	if buffer == nil || capacity <= 0 {
		return
	}
	bytes := unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(capacity))
	for index := range bytes {
		bytes[index] = 0
	}
	if len(bytes) > 1 {
		copy(bytes[:len(bytes)-1], message)
	}
}

type bufferTooSmallError struct {
	required int
}

func (e bufferTooSmallError) Error() string {
	return fmt.Sprintf("快照缓冲区不足，需要 %d 字节", e.required)
}

func main() {}
