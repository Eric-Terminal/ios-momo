#ifndef MIHOMO_CORE_H
#define MIHOMO_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint64_t MHCoreHandle;

typedef enum MHCoreResult {
    MHCoreResultOK = 0,
    MHCoreResultInvalidArgument = 1,
    MHCoreResultInvalidState = 2,
    MHCoreResultBusy = 3,
    MHCoreResultConfigError = 4,
    MHCoreResultNotFound = 5,
    MHCoreResultBufferTooSmall = 6,
    MHCoreResultCoreError = 7,
    MHCoreResultPanic = 99,
} MHCoreResult;

typedef enum MHCoreStack {
    MHCoreStackSystem = 0,
    MHCoreStackMixed = 1,
    MHCoreStackGVisor = 2,
    MHCoreStackMIPS = 3,
} MHCoreStack;

typedef enum MHCoreDataPath {
    MHCoreDataPathDirectUTUN = 0,
    MHCoreDataPathPacketFlow = 1,
} MHCoreDataPath;

typedef enum MHCoreTunnelMode {
    MHCoreTunnelModeGlobal = 0,
    MHCoreTunnelModeRule = 1,
    MHCoreTunnelModeDirect = 2,
} MHCoreTunnelMode;

typedef enum MHCoreJSONSection {
    MHCoreJSONSectionMetrics = 0,
    MHCoreJSONSectionProxies = 1,
    MHCoreJSONSectionConnections = 2,
    MHCoreJSONSectionRules = 3,
    MHCoreJSONSectionLogs = 4,
    MHCoreJSONSectionRuleProviders = 5,
    MHCoreJSONSectionInspectionSessions = 6,
    MHCoreJSONSectionInspectionStatus = 7,
} MHCoreJSONSection;

typedef enum MHCoreInspectionPressure {
    MHCoreInspectionPressureNormal = 0,
    MHCoreInspectionPressureCleanup = 1,
    MHCoreInspectionPressureEmergency = 2,
    MHCoreInspectionPressureDisabled = 3,
} MHCoreInspectionPressure;

MHCoreResult mh_core_create(
    const char *config_directory,
    const char *config_path,
    int64_t memory_limit_bytes,
    int32_t gc_percent,
    MHCoreHandle *out_handle,
    char *error_buffer,
    int32_t error_capacity
);

// Core 会在内部 dup tunnel_file_descriptor；调用方始终保留传入 fd 的所有权。
MHCoreResult mh_core_start(
    MHCoreHandle handle,
    int32_t tunnel_file_descriptor,
    MHCoreStack stack,
    MHCoreDataPath data_path,
    uint32_t mtu,
    char *error_buffer,
    int32_t error_capacity
);

// 配置字节只在调用期间借用；Core 会复制并在解析后擦除其中的私钥 DER。
MHCoreResult mh_core_configure_inspection(
    MHCoreHandle handle,
    const uint8_t *configuration,
    int32_t configuration_length,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_reload(
    MHCoreHandle handle,
    const char *config_directory,
    const char *config_path,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_stop(MHCoreHandle handle, char *error_buffer, int32_t error_capacity);
MHCoreResult mh_core_destroy(MHCoreHandle handle, char *error_buffer, int32_t error_capacity);

MHCoreResult mh_core_select_proxy(
    MHCoreHandle handle,
    const char *group_name,
    const char *proxy_name,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_test_proxy(
    MHCoreHandle handle,
    const char *group_name,
    const char *proxy_name,
    const char *test_url,
    int32_t timeout_milliseconds,
    uint16_t *out_delay,
    char *error_buffer,
    int32_t error_capacity
);

// 整组测速在移动桥内固定最多四路并发，避免节点握手造成扩展内存尖峰。
MHCoreResult mh_core_test_proxy_group(
    MHCoreHandle handle,
    const char *group_name,
    const char *test_url,
    int32_t timeout_milliseconds,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_close_connection(
    MHCoreHandle handle,
    const char *connection_id,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_close_all_connections(
    MHCoreHandle handle,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_set_mode(
    MHCoreHandle handle,
    MHCoreTunnelMode mode,
    char *error_buffer,
    int32_t error_capacity
);

// buffer 为空或容量不足时返回 BufferTooSmall，并通过 out_length 告知所需 JSON 字节数。
MHCoreResult mh_core_copy_snapshot(
    MHCoreHandle handle,
    uint8_t *buffer,
    int32_t capacity,
    int32_t *out_length,
    char *error_buffer,
    int32_t error_capacity
);

// rules/logs 使用 offset/limit 分页；Core 会对每种区段继续施加不可绕过的上限。
MHCoreResult mh_core_copy_json(
    MHCoreHandle handle,
    MHCoreJSONSection section,
    int32_t offset,
    int32_t limit,
    uint8_t *buffer,
    int32_t capacity,
    int32_t *out_length,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_trim_memory(MHCoreHandle handle, char *error_buffer, int32_t error_capacity);

MHCoreResult mh_core_set_inspection_pressure(
    MHCoreHandle handle,
    MHCoreInspectionPressure level,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_clear_inspection_sessions(
    MHCoreHandle handle,
    char *error_buffer,
    int32_t error_capacity
);

MHCoreResult mh_core_set_memory_limit(
    MHCoreHandle handle,
    int64_t memory_limit_bytes,
    char *error_buffer,
    int32_t error_capacity
);

#ifdef __cplusplus
}
#endif

#endif
