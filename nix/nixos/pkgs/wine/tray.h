#pragma once

#define TRAY_SIZE 32

enum tray_op { TRAY_INIT, TRAY_WAIT, TRAY_UPDATE, TRAY_REMOVE };

struct tray_update {
    unsigned int window;
    char app[1024], title[512];
    unsigned int pixels[TRAY_SIZE * TRAY_SIZE];
};

struct tray_click {
    unsigned int window, message;
    int x, y;
};
