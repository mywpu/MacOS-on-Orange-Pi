#include <SDL2/SDL.h>
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define TAG_FRAME 0x42464449u
#define TAG_POWER 0x57504449u
#define TAG_TOUCH 0x43544449u
#define TAG_KEY   0x594B4449u
#define TAG_WHEEL 0x52434449u

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_send_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_sock = -1;
static int g_running = 1;
static uint8_t *g_rgba = NULL;
static uint32_t g_w = 1280, g_h = 800;
static uint64_t g_seq = 0;

static int recv_exact(int fd, void *buf, size_t n) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < n) {
        ssize_t r = recv(fd, p + got, n - got, 0);
        if (r <= 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

static void send_all(const void *buf, size_t n) {
    pthread_mutex_lock(&g_send_lock);
    int fd = g_sock;
    if (fd >= 0) {
        const uint8_t *p = (const uint8_t *)buf;
        size_t sent = 0;
        while (sent < n) {
            ssize_t r = send(fd, p + sent, n - sent, MSG_NOSIGNAL);
            if (r <= 0) break;
            sent += (size_t)r;
        }
    }
    pthread_mutex_unlock(&g_send_lock);
}

static void send_touch(uint32_t finger, uint32_t phase, float x, float y) {
    struct __attribute__((packed)) {
        uint32_t tag, finger, phase;
        float x, y;
    } pkt = { TAG_TOUCH, finger, phase, x, y };
    send_all(&pkt, sizeof(pkt));
}

static void send_key(uint32_t usage, uint32_t down) {
    uint32_t pkt[5] = { TAG_KEY, 0x07u, usage, down ? 1u : 0u, 0u };
    send_all(pkt, sizeof(pkt));
}

static void send_wheel(float dy) {
    struct __attribute__((packed)) {
        uint32_t tag;
        float dy;
    } pkt = { TAG_WHEEL, dy };
    send_all(&pkt, sizeof(pkt));
}

static float clamp01(float v) {
    return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v);
}

static void *net_thread(void *arg) {
    int port = *(int *)arg;
    while (g_running) {
        int s = socket(AF_INET, SOCK_STREAM, 0);
        if (s < 0) { sleep(1); continue; }
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons((uint16_t)port);
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
        if (connect(s, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
            close(s);
            sleep(1);
            continue;
        }
        int one = 1;
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        pthread_mutex_lock(&g_send_lock);
        g_sock = s;
        pthread_mutex_unlock(&g_send_lock);

        uint8_t *tmp = NULL;
        size_t tmp_cap = 0;
        while (g_running) {
            uint32_t hdr[4];
            if (recv_exact(s, hdr, sizeof(hdr)) != 0) break;
            if (hdr[0] == TAG_FRAME) {
                uint32_t w = hdr[1], h = hdr[2];
                size_t sz = (size_t)w * (size_t)h * 4;
                if (sz == 0 || sz > 64 * 1024 * 1024) break;
                if (sz > tmp_cap) {
                    free(tmp);
                    tmp = (uint8_t *)malloc(sz);
                    if (!tmp) break;
                    tmp_cap = sz;
                }
                if (recv_exact(s, tmp, sz) != 0) break;
                pthread_mutex_lock(&g_lock);
                if (!g_rgba || g_w != w || g_h != h) {
                    free(g_rgba);
                    g_rgba = (uint8_t *)malloc(sz);
                    g_w = w; g_h = h;
                }
                if (g_rgba) {
                    memcpy(g_rgba, tmp, sz);
                    g_seq++;
                }
                pthread_mutex_unlock(&g_lock);
            } else if (hdr[0] == TAG_POWER) {
                // ignore power toggle
            }
        }
        free(tmp);
        pthread_mutex_lock(&g_send_lock);
        g_sock = -1;
        pthread_mutex_unlock(&g_send_lock);
        close(s);
        sleep(1);
    }
    return NULL;
}

int main(int argc, char **argv) {
    int port = (argc > 1) ? atoi(argv[1]) : 27042;
    setenv("SDL_VIDEODRIVER", "kmsdrm", 0);

    // Wait until an HDMI monitor / DRM display is actually attached
    while (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_EVENTS) != 0) {
        fprintf(stderr, "[hdmi-panel] waiting for HDMI display (%s)...\n", SDL_GetError());
        sleep(5);
    }

    SDL_Window *win = SDL_CreateWindow("macOS 27",
        SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED, 0, 0,
        SDL_WINDOW_FULLSCREEN_DESKTOP);
    if (!win) {
        fprintf(stderr, "[hdmi-panel] SDL_CreateWindow failed: %s\n", SDL_GetError());
        return 1;
    }
    SDL_Renderer *ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!ren) ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_SOFTWARE);
    SDL_SetRelativeMouseMode(SDL_TRUE);
    SDL_ShowCursor(SDL_DISABLE);

    pthread_t th;
    pthread_create(&th, NULL, net_thread, &port);

    SDL_Texture *tex = NULL;
    uint32_t tex_w = 0, tex_h = 0;
    uint64_t last_seq = 0;

    while (g_running) {
        SDL_Event ev;
        while (SDL_PollEvent(&ev)) {
            if (ev.type == SDL_QUIT) {
                g_running = 0;
            } else if (ev.type == SDL_MOUSEMOTION) {
                float nx = clamp01(0.5f + (ev.motion.xrel * 0.8f) / (float)(tex_w ? tex_w : 1280));
                float ny = clamp01(0.5f + (ev.motion.yrel * 0.8f) / (float)(tex_h ? tex_h : 800));
                send_touch(0, 0, 0.5f, 0.5f);
                send_touch(0, 1, nx, ny);
                send_touch(0, 3, nx, ny);
            } else if (ev.type == SDL_MOUSEBUTTONDOWN) {
                if (ev.button.button == SDL_BUTTON_LEFT) {
                    send_touch(0, 0, 0.5f, 0.5f);
                    usleep(15000);
                    send_touch(0, 2, 0.5f, 0.5f);
                } else if (ev.button.button == SDL_BUTTON_RIGHT) {
                    send_touch(0, 0, 0.5f, 0.5f);
                    send_touch(1, 0, 0.5f, 0.5f);
                    usleep(15000);
                    send_touch(1, 2, 0.5f, 0.5f);
                    send_touch(0, 2, 0.5f, 0.5f);
                }
            } else if (ev.type == SDL_MOUSEWHEEL) {
                send_wheel((float)ev.wheel.y * 1.5f);
            } else if (ev.type == SDL_KEYDOWN || ev.type == SDL_KEYUP) {
                SDL_Keymod mod = SDL_GetModState();
                if (ev.type == SDL_KEYDOWN && (mod & KMOD_CTRL) && (mod & KMOD_ALT) &&
                    ev.key.keysym.scancode == SDL_SCANCODE_Q) {
                    g_running = 0;
                    break;
                }
                uint32_t sc = (uint32_t)ev.key.keysym.scancode;
                if (sc > 0 && sc <= 0xE7) {
                    send_key(sc, ev.type == SDL_KEYDOWN ? 1u : 0u);
                }
            }
        }

        pthread_mutex_lock(&g_lock);
        if (g_rgba && g_seq != last_seq) {
            if (!tex || tex_w != g_w || tex_h != g_h) {
                if (tex) SDL_DestroyTexture(tex);
                tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_ABGR8888, SDL_TEXTUREACCESS_STREAMING, (int)g_w, (int)g_h);
                tex_w = g_w; tex_h = g_h;
            }
            SDL_UpdateTexture(tex, NULL, g_rgba, (int)(g_w * 4));
            last_seq = g_seq;
        }
        pthread_mutex_unlock(&g_lock);

        SDL_RenderClear(ren);
        if (tex) SDL_RenderCopy(ren, tex, NULL, NULL);
        SDL_RenderPresent(ren);
        SDL_Delay(16);
    }

    if (tex) SDL_DestroyTexture(tex);
    SDL_DestroyRenderer(ren);
    SDL_DestroyWindow(win);
    SDL_Quit();
    return 0;
}
