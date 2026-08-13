package mobilecore

import "errors"

var (
	ErrInvalidArgument = errors.New("参数无效")
	ErrInvalidState    = errors.New("Core 状态不允许当前操作")
	ErrBusy            = errors.New("已有 Core 实例尚未销毁")
	ErrConfig          = errors.New("运行配置无效")
	ErrNotFound        = errors.New("对象不存在")
)

type ResultCode int32

const (
	ResultOK ResultCode = iota
	ResultInvalidArgument
	ResultInvalidState
	ResultBusy
	ResultConfigError
	ResultNotFound
	ResultBufferTooSmall
	ResultCoreError
	ResultPanic ResultCode = 99
)

func CodeForError(err error) ResultCode {
	switch {
	case err == nil:
		return ResultOK
	case errors.Is(err, ErrInvalidArgument):
		return ResultInvalidArgument
	case errors.Is(err, ErrInvalidState):
		return ResultInvalidState
	case errors.Is(err, ErrBusy):
		return ResultBusy
	case errors.Is(err, ErrConfig):
		return ResultConfigError
	case errors.Is(err, ErrNotFound):
		return ResultNotFound
	default:
		return ResultCoreError
	}
}
