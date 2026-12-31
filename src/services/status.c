#include <systemd/sd-bus.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct status {
    int network, bluetooth, battery, charging;
    int wifi;
};

struct system_status {
    sd_bus *bus;
    struct status state;
};

static int property(sd_bus_message *msg, void *data, sd_bus_error *error) {
    int *target = data;
    if (sd_bus_message_is_method_error(msg, NULL)) return 0;
    const char *signature;
    if (sd_bus_message_peek_type(msg, NULL, &signature) <= 0 ||
        sd_bus_message_enter_container(msg, 'v', signature) <= 0) return 0;
    if (!strcmp(signature, "b")) {
        int value;
        if (sd_bus_message_read(msg, "b", &value) > 0) *target = value;
    } else if (!strcmp(signature, "u")) {
        uint32_t value;
        if (sd_bus_message_read(msg, "u", &value) > 0) *target = value;
    } else if (!strcmp(signature, "s")) {
        const char *value;
        if (sd_bus_message_read(msg, "s", &value) > 0) *target = !strcmp(value, "802-11-wireless");
    } else if (!strcmp(signature, "d")) {
        double value;
        if (sd_bus_message_read(msg, "d", &value) > 0 && value >= 0 && value <= 100)
            *target = (int)(value + 0.5);
    }
    return 0;
}

static void query(struct system_status *system, const char *service, const char *path,
                  const char *iface, const char *name, int *dest) {
    sd_bus_call_method_async(system->bus, NULL, service, path, "org.freedesktop.DBus.Properties",
                             "Get", property, dest, "ss", iface, name);
}

static void refresh(struct system_status *system, const char *iface) {
    if (!iface || !strcmp(iface, "org.freedesktop.NetworkManager")) {
        query(system, "org.freedesktop.NetworkManager", "/org/freedesktop/NetworkManager",
              "org.freedesktop.NetworkManager", "State", &system->state.network);
        query(system, "org.freedesktop.NetworkManager", "/org/freedesktop/NetworkManager",
              "org.freedesktop.NetworkManager", "PrimaryConnectionType", &system->state.wifi);
    }
    if (!iface || !strcmp(iface, "org.bluez.Adapter1"))
        query(system, "org.bluez", "/org/bluez/hci0", "org.bluez.Adapter1", "Powered", &system->state.bluetooth);
    if (!iface || !strcmp(iface, "org.freedesktop.UPower.Device")) {
        const char *path = "/org/freedesktop/UPower/devices/DisplayDevice";
        query(system, "org.freedesktop.UPower", path, "org.freedesktop.UPower.Device", "Percentage", &system->state.battery);
        query(system, "org.freedesktop.UPower", path, "org.freedesktop.UPower.Device", "State", &system->state.charging);
    }
}

static int changed(sd_bus_message *msg, void *data, sd_bus_error *error) {
    const char *iface;
    if (sd_bus_message_read(msg, "s", &iface) > 0) refresh(data, iface);
    return 0;
}

static void initial_power(struct status *state) {
    DIR *dir = opendir("/sys/class/power_supply");
    if (!dir) return;
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (strncmp(entry->d_name, "BAT", 3)) continue;
        char path[320], status[32];
        snprintf(path, sizeof(path), "/sys/class/power_supply/%s/capacity", entry->d_name);
        FILE *file = fopen(path, "r");
        if (!file) continue;
        int capacity;
        int valid = fscanf(file, "%d", &capacity) == 1 && capacity >= 0 && capacity <= 100;
        fclose(file);
        if (!valid) continue;
        state->battery = capacity;
        snprintf(path, sizeof(path), "/sys/class/power_supply/%s/status", entry->d_name);
        file = fopen(path, "r");
        if (file) {
            if (fscanf(file, "%31s", status) == 1) state->charging = !strcmp(status, "Charging");
            fclose(file);
        }
        break;
    }
    closedir(dir);
}

struct system_status *darth_status_create(void) {
    struct system_status *system = calloc(1, sizeof(*system));
    if (!system) return NULL;
    system->state = (struct status){-1, -1, -1, 0, -1};
    initial_power(&system->state);
    if (sd_bus_open_system(&system->bus) < 0) return system;
    const char *matches[] = {
        "type='signal',sender='org.freedesktop.NetworkManager',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/freedesktop/NetworkManager'",
        "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/bluez/hci0'",
        "type='signal',sender='org.freedesktop.UPower',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/freedesktop/UPower/devices/DisplayDevice'",
    };
    for (unsigned i = 0; i < sizeof(matches) / sizeof(*matches); ++i)
        sd_bus_add_match_async(system->bus, NULL, matches[i], changed, NULL, system);
    refresh(system, NULL);
    return system;
}

void darth_status_destroy(struct system_status *system) {
    if (!system) return;
    sd_bus_unref(system->bus);
    free(system);
}

int darth_status_fd(struct system_status *system) {
    return system->bus ? sd_bus_get_fd(system->bus) : -1;
}

int darth_status_dispatch(struct system_status *system, struct status *state) {
    int result = 0;
    if (system->bus) {
        do result = sd_bus_process(system->bus, NULL); while (result > 0);
        if (result < 0) system->bus = sd_bus_unref(system->bus);
    }
    *state = system->state;
    return result;
}

void darth_clock(char *clock, char *date) {
    time_t now = time(NULL);
    struct tm local;
    if (!localtime_r(&now, &local)) return;
    strftime(clock, 6, "%H:%M", &local);
    strftime(date, 16, "%a, %d %b", &local);
}
