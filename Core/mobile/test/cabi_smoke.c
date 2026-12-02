#include "MihomoCore.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

_Static_assert(MHCoreStackSystem == 0, "System 的 C ABI 枚举值必须为 0");
_Static_assert(MHCoreStackMixed == 1, "Mixed 的 C ABI 枚举值必须为 1");
_Static_assert(MHCoreStackGVisor == 2, "gVisor 的 C ABI 枚举值必须为 2");
_Static_assert(MHCoreStackMIPS == 3, "MIPS 的 C ABI 枚举值必须为 3");

static void require_result(MHCoreResult actual, MHCoreResult expected, const char *operation, const char *error) {
    if (actual == expected) {
        return;
    }
    fprintf(stderr, "%s 返回 %d，期望 %d：%s\n", operation, actual, expected, error);
    exit(1);
}

static void require_snapshot(MHCoreHandle handle, const char *state_field, const char *stack_field) {
    char error[4096] = {0};
    int32_t required = 0;
    require_result(
        mh_core_copy_snapshot(handle, NULL, 0, &required, error, sizeof(error)),
        MHCoreResultBufferTooSmall,
        "读取快照长度",
        error
    );
    if (required <= 0) {
        fprintf(stderr, "快照长度无效：%d\n", required);
        exit(1);
    }

    uint8_t snapshot[4096] = {0};
    require_result(
        mh_core_copy_snapshot(handle, snapshot, sizeof(snapshot) - 1, &required, error, sizeof(error)),
        MHCoreResultOK,
        "复制快照",
        error
    );
    const char *json = (const char *)snapshot;
    int stack_matches = stack_field == NULL
        ? strstr(json, "\"stack\":") == NULL
        : strstr(json, stack_field) != NULL;
    if (strstr(json, state_field) == NULL || !stack_matches) {
        fprintf(stderr, "快照状态或运行协议栈与预期不符：%s\n", json);
        exit(1);
    }
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "用法：cabi_smoke <配置目录> <规范 JSON>\n");
        return 2;
    }

    char error[4096] = {0};
    MHCoreHandle handle = 0;
    require_result(
        mh_core_create(argv[1], argv[2], 128 * 1024 * 1024, 100, &handle, error, sizeof(error)),
        MHCoreResultOK,
        "create",
        error
    );
    if (handle == 0) {
        fprintf(stderr, "create 没有返回有效句柄\n");
        return 1;
    }

    char inspection_configuration[8192] = {0};
    int inspection_length = snprintf(
        inspection_configuration,
        sizeof(inspection_configuration),
        "{\"policy\":{\"enabled\":false},\"caCertificateDER\":null,"
        "\"caPrivateKeyDER\":null,\"storageDirectory\":\"%s/inspection\"}",
        argv[1]
    );
    if (inspection_length <= 0 || inspection_length >= (int)sizeof(inspection_configuration)) {
        fprintf(stderr, "HTTPS 解密测试配置长度无效\n");
        return 1;
    }
    require_result(
        mh_core_configure_inspection(
            handle,
            (const uint8_t *)inspection_configuration,
            inspection_length,
            error,
            sizeof(error)
        ),
        MHCoreResultOK,
        "configure-inspection",
        error
    );

    require_snapshot(handle, "\"state\":\"created\"", NULL);

    int32_t required = 0;
    require_result(
        mh_core_copy_json(
            handle,
            MHCoreJSONSectionMetrics,
            0,
            0,
            NULL,
            0,
            &required,
            error,
            sizeof(error)
        ),
        MHCoreResultBufferTooSmall,
        "json-size",
        error
    );
    require_result(
        mh_core_copy_json(handle, 99, 0, 0, NULL, 0, &required, error, sizeof(error)),
        MHCoreResultInvalidArgument,
        "json-invalid-section",
        error
    );
    require_result(
        mh_core_copy_json(
            handle,
            MHCoreJSONSectionInspectionStatus,
            0,
            0,
            NULL,
            0,
            &required,
            error,
            sizeof(error)
        ),
        MHCoreResultBufferTooSmall,
        "inspection-status",
        error
    );
    require_result(
        mh_core_test_proxy(handle, "节点选择", NULL, "https://example.com", 5000, NULL, error, sizeof(error)),
        MHCoreResultInvalidArgument,
        "test-proxy-invalid-pointer",
        error
    );

    int packet_bridge[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_DGRAM, 0, packet_bridge) != 0) {
        perror("socketpair");
        return 1;
    }
    require_result(
        mh_core_start(
            handle,
            packet_bridge[1],
            MHCoreStackGVisor,
            MHCoreDataPathPacketFlow,
            9000,
            error,
            sizeof(error)
        ),
        MHCoreResultOK,
        "start-packet-bridge",
        error
    );
    require_snapshot(handle, "\"state\":\"running\"", "\"stack\":\"gvisor\"");
    require_result(
        mh_core_reload(handle, argv[1], argv[2], error, sizeof(error)),
        MHCoreResultOK,
        "重载 Core",
        error
    );
    require_snapshot(handle, "\"state\":\"running\"", "\"stack\":\"gvisor\"");
    require_result(
        mh_core_set_mode(handle, MHCoreTunnelModeDirect, error, sizeof(error)),
        MHCoreResultOK,
        "set-mode",
        error
    );
    require_result(
        mh_core_set_inspection_pressure(
            handle,
            MHCoreInspectionPressureEmergency,
            error,
            sizeof(error)
        ),
        MHCoreResultOK,
        "inspection-pressure",
        error
    );
    require_result(
        mh_core_clear_inspection_sessions(handle, error, sizeof(error)),
        MHCoreResultOK,
        "inspection-clear",
        error
    );
    require_result(
        mh_core_close_all_connections(handle, error, sizeof(error)),
        MHCoreResultOK,
        "close-all-connections",
        error
    );
    close(packet_bridge[1]);
    packet_bridge[1] = -1;
    require_result(mh_core_stop(handle, error, sizeof(error)), MHCoreResultOK, "stop", error);
    require_snapshot(handle, "\"state\":\"stopped\"", NULL);
    close(packet_bridge[0]);

    require_result(mh_core_destroy(handle, error, sizeof(error)), MHCoreResultOK, "destroy", error);
    require_result(
        mh_core_destroy(handle, error, sizeof(error)),
        MHCoreResultNotFound,
        "destroy-again",
        error
    );
    return 0;
}
