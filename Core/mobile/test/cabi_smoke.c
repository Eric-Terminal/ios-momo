#include "MihomoCore.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static void require_result(MHCoreResult actual, MHCoreResult expected, const char *operation, const char *error) {
    if (actual == expected) {
        return;
    }
    fprintf(stderr, "%s 返回 %d，期望 %d：%s\n", operation, actual, expected, error);
    exit(1);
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

    int32_t required = 0;
    require_result(
        mh_core_copy_snapshot(handle, NULL, 0, &required, error, sizeof(error)),
        MHCoreResultBufferTooSmall,
        "snapshot-size",
        error
    );
    if (required <= 0) {
        fprintf(stderr, "快照长度无效：%d\n", required);
        return 1;
    }

    uint8_t *snapshot = calloc((size_t)required + 1, 1);
    if (snapshot == NULL) {
        fprintf(stderr, "无法分配快照缓冲区\n");
        return 1;
    }
    require_result(
        mh_core_copy_snapshot(handle, snapshot, required, &required, error, sizeof(error)),
        MHCoreResultOK,
        "snapshot-copy",
        error
    );
    if (strstr((const char *)snapshot, "\"state\":\"created\"") == NULL) {
        fprintf(stderr, "快照缺少 created 状态：%s\n", snapshot);
        free(snapshot);
        return 1;
    }
    free(snapshot);

    required = 0;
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
