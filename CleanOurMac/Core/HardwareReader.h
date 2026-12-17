#ifndef HARDWARE_READER_H
#define HARDWARE_READER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 内置 NVMe SSD 的 SMART 健康信息（仅读取，不修改磁盘状态）
typedef struct {
    int ok;
    char error[128];
    char model[64];
    char serial[32];
    char firmware[16];
    uint8_t criticalWarning;
    double temperatureC;
    uint8_t availableSpare;
    uint8_t spareThreshold;
    uint8_t percentageUsed;
    uint64_t bytesWritten;
    uint64_t bytesRead;
    uint64_t powerOnHours;
    uint64_t powerCycles;
    uint64_t unsafeShutdowns;
    uint64_t mediaErrors;
} COMNVMeHealth;

/// 读取 Apple 内置 NVMe SSD 的 SMART 数据。返回 0 表示成功。
int com_read_nvme_health(COMNVMeHealth *out);

/// 单条 HID 温度传感器读数
typedef struct {
    char name[128];
    double value;
} COMHIDSensor;

/// 读取 Apple Silicon HID sensor hub 的全部温度传感器（摄氏度）。返回写入的条数。
int com_read_hid_temperature_sensors(COMHIDSensor *out, int maxCount);

/// 释放 HID 传感器缓存（例如系统唤醒后调用）
void com_reset_hid_sensors(void);

/// 请求内核丢弃可回收（purgeable）内存；不关闭进程、不清空文件、无需管理员权限。
/// 返回 0 表示内核接受了请求（不代表释放了多少字节）。
int com_purge_purgable_memory(void);

#ifdef __cplusplus
}
#endif

#endif /* HARDWARE_READER_H */
