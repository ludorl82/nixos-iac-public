/* kiosk-keys — the rack keyboard types into the kiosk, and only there.
 *
 * WHY (2026-10-10). Ludo wants to log into stella from its own face of the
 * cube, through its iKVM, instead of Ctrl+Alt+F2 on the console. But the
 * kernel's keyboard handler feeds EVERY keyboard to the active virtual
 * terminal, whatever its logind seat: a key typed on the rack reached
 * stella's console directly AND through the iKVM, twice; and keys typed on
 * any other face (bob's iKVM, the work laptop) would land in a shell left
 * open on stella's console. That is why tty1 showed the journal, read-only.
 *
 * So this takes every keyboard of the kiosk seat for itself (EVIOCGRAB: the
 * kernel's console and libinput get nothing from it any more) and replays its
 * keys into the compositor as a Wayland virtual keyboard
 * (zwp_virtual_keyboard_v1, offered by Wayfire and sway). A uinput device
 * would not do: the kernel's keyboard handler attaches to virtual devices
 * too.
 *
 *   kiosk-keys <glob> <exclude> <xkb-options> [<mouse-glob> <hid-file>]
 *
 * <glob>     the keyboards to take (udev links them as
 *            /dev/input/kiosk-key-*, modules/kiosk.nix); looked at again
 *            every two seconds, since the USB switch takes them away and back
 * <exclude>  a device left alone (the numpad: evsieve holds it)
 * <xkb-options> e.g. ctrl:nocaps
 *
 * Ctrl+Alt+F1..F10: Wayfire takes them as a VT switch by key code, whatever
 * the keymap, but only when Ctrl and Alt are the only modifiers down
 * (check_vt_switch, Wayfire 0.10.1; wlroots leaves locked modifiers out, so
 * Num Lock does not count). So while Ctrl and Alt are both down, this
 * keyboard also reports Mod3, which nothing in a us keymap uses, as latched:
 * the combination then reaches the iKVM, and stella's console changes
 * (2026-10-12; srvrkeys:none and a locked Num Lock did nothing).
 *
 * A MACHINE WITH NO BMC (2026-10-20, vega). Its screen comes through a
 * capture card; its keyboard and mouse are a CH9329 plugged into it, driven
 * over a serial adapter on this host. While the desktop shown has one,
 * kiosk-desktop writes the adapter's path into <hid-file>; then the rack
 * keyboard's keys go to the CH9329 as USB HID reports instead of the
 * compositor, and the rack mice (<mouse-glob>) are taken too and sent as
 * relative moves. On every other desktop the mice are let go, and libinput
 * has them back. The numpad is never taken here, so it can always leave.
 * CH9329 protocol: frames 57 AB 00 <cmd> <len> <data> <sum>, 9600 bauds by
 * default; cmd 02 = keyboard report, 05 = relative mouse (CH9329 datasheet
 * and protocol, github.com/sjmf/kvm-serial). The compositor sees none of
 * those keys, so its idle timer would blank the screen while someone types
 * to vega: kiosk-desktop poke restarts it, and when the screen is asleep the
 * first key only wakes it, it is not sent.
 *
 * Ctrl+Shift+digit (2026-10-24): Wayfire's face bindings never see those
 * keys either, so this runs kiosk-desktop itself (goto N, 0 = reload), like
 * the numpad, and vega gets the Ctrl and Shift but not the digit. Same price
 * as on the iKVM faces: Ctrl+Shift+digit cannot be typed into vega. The
 * modifiers are followed as pressed, whether the screen is asleep or not.
 * When the keymap makes Caps Lock a Ctrl (ctrl:nocaps), it is sent to vega
 * as a left Ctrl, and counts as one for the shortcuts: same as on the other
 * faces.
 *
 * The keymap is us/pc105, the host's. Exits when the compositor goes away;
 * the grabs go with the process, and kiosk.nix restarts it.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include "virtual-keyboard-unstable-v1-client-protocol.h"

#define MAXDEV 32

extern char **environ;

static struct wl_seat *seat;
static struct zwp_virtual_keyboard_manager_v1 *manager;
static struct {
  int fd;
  dev_t rdev;
  char path[256];
  unsigned char held[KEY_MAX / 8 + 1];  /* keys down on this device */
} devs[MAXDEV];
static int ndevs;

/* The rack mice, held only while the desktop shown has a CH9329. */
static struct { int fd; dev_t rdev; } mice[MAXDEV];
static int nmice;
static unsigned micegen;  /* bumped whenever the set of mice changes */

static void global(void *data, struct wl_registry *reg, uint32_t name,
                   const char *iface, uint32_t version) {
  (void)data; (void)version;
  if (!seat && strcmp(iface, wl_seat_interface.name) == 0)
    seat = wl_registry_bind(reg, name, &wl_seat_interface, 1);
  else if (strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name) == 0)
    manager = wl_registry_bind(reg, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
}
static void global_remove(void *data, struct wl_registry *reg, uint32_t name) {
  (void)data; (void)reg; (void)name;
}
static const struct wl_registry_listener registry_listener = { global, global_remove };

static uint32_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint32_t)(ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
}

/* Take every keyboard matching the glob that is not taken yet. */
static void scan(const char *pattern, dev_t exclude) {
  glob_t g;
  if (glob(pattern, 0, NULL, &g) != 0) return;
  for (size_t i = 0; i < g.gl_pathc && ndevs < MAXDEV; i++) {
    struct stat st;
    if (stat(g.gl_pathv[i], &st) != 0 || st.st_rdev == exclude) continue;
    int known = 0;
    for (int j = 0; j < ndevs; j++) known |= devs[j].rdev == st.st_rdev;
    if (known) continue;
    int fd = open(g.gl_pathv[i], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    if (ioctl(fd, EVIOCGRAB, 1) != 0) { close(fd); continue; }  /* held by someone else */
    memset(&devs[ndevs], 0, sizeof devs[ndevs]);
    devs[ndevs].fd = fd;
    devs[ndevs].rdev = st.st_rdev;
    snprintf(devs[ndevs].path, sizeof devs[ndevs].path, "%s", g.gl_pathv[i]);
    fprintf(stderr, "kiosk-keys: took %s\n", devs[ndevs].path);
    ndevs++;
  }
  globfree(&g);
}

/* Same for the mice, while a CH9329 is in use. */
static void scan_mice(const char *pattern, dev_t exclude) {
  glob_t g;
  if (!pattern || glob(pattern, 0, NULL, &g) != 0) return;
  for (size_t i = 0; i < g.gl_pathc && nmice < MAXDEV; i++) {
    struct stat st;
    if (stat(g.gl_pathv[i], &st) != 0 || st.st_rdev == exclude) continue;
    int known = 0;
    for (int j = 0; j < nmice; j++) known |= mice[j].rdev == st.st_rdev;
    if (known) continue;
    int fd = open(g.gl_pathv[i], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    if (ioctl(fd, EVIOCGRAB, 1) != 0) { close(fd); continue; }
    mice[nmice].fd = fd;
    mice[nmice].rdev = st.st_rdev;
    fprintf(stderr, "kiosk-keys: took mouse %s\n", g.gl_pathv[i]);
    nmice++;
    micegen++;
  }
  globfree(&g);
}

static void release_mice(void) {
  for (int i = 0; i < nmice; i++) close(mice[i].fd);  /* closing ends the grab */
  nmice = 0;
  micegen++;
}

static struct zwp_virtual_keyboard_v1 *kbd;
static struct xkb_state *state;
static uint32_t mods[4];
static uint32_t mod3;  /* latched while Ctrl and Alt are down, see above */

/* One key to the compositor, with the modifiers it changes. */
static void key(int i, unsigned code, int down) {
  if (code > KEY_MAX) return;
  if (down) devs[i].held[code / 8] |= 1 << (code % 8);
  else devs[i].held[code / 8] &= ~(1 << (code % 8));
  xkb_state_update_key(state, code + 8, down ? XKB_KEY_DOWN : XKB_KEY_UP);
  zwp_virtual_keyboard_v1_key(kbd, now_ms(), code,
                              down ? WL_KEYBOARD_KEY_STATE_PRESSED : WL_KEYBOARD_KEY_STATE_RELEASED);
  uint32_t m[4] = {
    xkb_state_serialize_mods(state, XKB_STATE_MODS_DEPRESSED),
    xkb_state_serialize_mods(state, XKB_STATE_MODS_LATCHED),
    xkb_state_serialize_mods(state, XKB_STATE_MODS_LOCKED),
    xkb_state_serialize_layout(state, XKB_STATE_LAYOUT_EFFECTIVE),
  };
  if (xkb_state_mod_name_is_active(state, XKB_MOD_NAME_CTRL, XKB_STATE_MODS_DEPRESSED) > 0 &&
      xkb_state_mod_name_is_active(state, XKB_MOD_NAME_ALT, XKB_STATE_MODS_DEPRESSED) > 0)
    m[1] |= mod3;
  if (memcmp(m, mods, sizeof m) != 0) {
    memcpy(mods, m, sizeof m);
    zwp_virtual_keyboard_v1_modifiers(kbd, m[0], m[1], m[2], m[3]);
  }
}

/* Release in the compositor what device i holds (it went away, or the keys
 * are about to go to a CH9329): a Ctrl must not stay down in the kiosk. */
static void release_held(int i) {
  for (unsigned code = 0; code <= KEY_MAX; code++)
    if (devs[i].held[code / 8] & (1 << (code % 8))) key(i, code, 0);
}

/* --- CH9329 ---------------------------------------------------------- */

/* Linux key code -> USB HID usage (keyboard page), the keys of a pc105
 * keyboard. 0 = not sent. The modifiers are bits of the report, below. */
static const unsigned char usage[KEY_MAX + 1] = {
  [KEY_A] = 0x04, [KEY_B] = 0x05, [KEY_C] = 0x06, [KEY_D] = 0x07, [KEY_E] = 0x08,
  [KEY_F] = 0x09, [KEY_G] = 0x0a, [KEY_H] = 0x0b, [KEY_I] = 0x0c, [KEY_J] = 0x0d,
  [KEY_K] = 0x0e, [KEY_L] = 0x0f, [KEY_M] = 0x10, [KEY_N] = 0x11, [KEY_O] = 0x12,
  [KEY_P] = 0x13, [KEY_Q] = 0x14, [KEY_R] = 0x15, [KEY_S] = 0x16, [KEY_T] = 0x17,
  [KEY_U] = 0x18, [KEY_V] = 0x19, [KEY_W] = 0x1a, [KEY_X] = 0x1b, [KEY_Y] = 0x1c,
  [KEY_Z] = 0x1d,
  [KEY_1] = 0x1e, [KEY_2] = 0x1f, [KEY_3] = 0x20, [KEY_4] = 0x21, [KEY_5] = 0x22,
  [KEY_6] = 0x23, [KEY_7] = 0x24, [KEY_8] = 0x25, [KEY_9] = 0x26, [KEY_0] = 0x27,
  [KEY_ENTER] = 0x28, [KEY_ESC] = 0x29, [KEY_BACKSPACE] = 0x2a, [KEY_TAB] = 0x2b,
  [KEY_SPACE] = 0x2c, [KEY_MINUS] = 0x2d, [KEY_EQUAL] = 0x2e, [KEY_LEFTBRACE] = 0x2f,
  [KEY_RIGHTBRACE] = 0x30, [KEY_BACKSLASH] = 0x31, [KEY_SEMICOLON] = 0x33,
  [KEY_APOSTROPHE] = 0x34, [KEY_GRAVE] = 0x35, [KEY_COMMA] = 0x36, [KEY_DOT] = 0x37,
  [KEY_SLASH] = 0x38, [KEY_CAPSLOCK] = 0x39,
  [KEY_F1] = 0x3a, [KEY_F2] = 0x3b, [KEY_F3] = 0x3c, [KEY_F4] = 0x3d, [KEY_F5] = 0x3e,
  [KEY_F6] = 0x3f, [KEY_F7] = 0x40, [KEY_F8] = 0x41, [KEY_F9] = 0x42, [KEY_F10] = 0x43,
  [KEY_F11] = 0x44, [KEY_F12] = 0x45,
  [KEY_SYSRQ] = 0x46, [KEY_SCROLLLOCK] = 0x47, [KEY_PAUSE] = 0x48, [KEY_INSERT] = 0x49,
  [KEY_HOME] = 0x4a, [KEY_PAGEUP] = 0x4b, [KEY_DELETE] = 0x4c, [KEY_END] = 0x4d,
  [KEY_PAGEDOWN] = 0x4e, [KEY_RIGHT] = 0x4f, [KEY_LEFT] = 0x50, [KEY_DOWN] = 0x51,
  [KEY_UP] = 0x52,
  [KEY_NUMLOCK] = 0x53, [KEY_KPSLASH] = 0x54, [KEY_KPASTERISK] = 0x55, [KEY_KPMINUS] = 0x56,
  [KEY_KPPLUS] = 0x57, [KEY_KPENTER] = 0x58, [KEY_KP1] = 0x59, [KEY_KP2] = 0x5a,
  [KEY_KP3] = 0x5b, [KEY_KP4] = 0x5c, [KEY_KP5] = 0x5d, [KEY_KP6] = 0x5e, [KEY_KP7] = 0x5f,
  [KEY_KP8] = 0x60, [KEY_KP9] = 0x61, [KEY_KP0] = 0x62, [KEY_KPDOT] = 0x63,
  [KEY_102ND] = 0x64, [KEY_COMPOSE] = 0x65, [KEY_KPEQUAL] = 0x67,
};

static int capsctrl;  /* the keymap makes Caps Lock a Ctrl */

static unsigned char modbit(unsigned code) {
  switch (code) {
  case KEY_CAPSLOCK: return capsctrl ? 0x01 : 0;
  case KEY_LEFTCTRL: return 0x01;
  case KEY_LEFTSHIFT: return 0x02;
  case KEY_LEFTALT: return 0x04;
  case KEY_LEFTMETA: return 0x08;
  case KEY_RIGHTCTRL: return 0x10;
  case KEY_RIGHTSHIFT: return 0x20;
  case KEY_RIGHTALT: return 0x40;
  case KEY_RIGHTMETA: return 0x80;
  default: return 0;
  }
}

static const char *hidfile;   /* written by kiosk-desktop: the adapter in use, or absent */
static char asleep[512];      /* kiosk-desktop's "screen is off" flag, next to hidfile */
static int hidfd = -1;
static char hidpath[256];
static unsigned char kbmod, kbkeys[6];
static unsigned char physmod;  /* modifiers held on the rack keyboards, sent or not */
static unsigned char mbtn;
static int mdx, mdy, mwheel, mpending;
static uint32_t mlast, lastpoke, lastopen;

static void hid_send(unsigned char cmd, const unsigned char *data, unsigned char len) {
  if (hidfd < 0) return;
  unsigned char f[5 + 8 + 1] = { 0x57, 0xab, 0x00, cmd, len };
  unsigned sum = 0x57 + 0xab + cmd + len;
  for (unsigned char i = 0; i < len; i++) { f[5 + i] = data[i]; sum += data[i]; }
  f[5 + len] = (unsigned char)sum;
  ssize_t n = write(hidfd, f, 6 + len);
  if (n < 0 && errno != EAGAIN) {
    fprintf(stderr, "kiosk-keys: %s: %s, let go\n", hidpath, strerror(errno));
    close(hidfd);
    hidfd = -1;
  }
}

static void hid_keyboard(void) {
  unsigned char d[8] = { kbmod, 0 };
  memcpy(d + 2, kbkeys, 6);
  hid_send(0x02, d, 8);
}

/* Relative moves are 8-bit: a big move goes as several frames. */
static void hid_mouse(void) {
  do {
    int x = mdx > 127 ? 127 : mdx < -127 ? -127 : mdx;
    int y = mdy > 127 ? 127 : mdy < -127 ? -127 : mdy;
    int w = mwheel > 127 ? 127 : mwheel < -127 ? -127 : mwheel;
    unsigned char d[5] = { 0x01, mbtn, (unsigned char)(signed char)x,
                           (unsigned char)(signed char)y, (unsigned char)(signed char)w };
    hid_send(0x05, d, 5);
    mdx -= x; mdy -= y; mwheel -= w;
  } while (mdx || mdy || mwheel);
  mpending = 0;
  mlast = now_ms();
}

static void hid_key(unsigned code, int down) {
  unsigned char bit = modbit(code);
  if (bit) {
    if (down) kbmod |= bit; else kbmod &= ~bit;
  } else {
    unsigned char u = code <= KEY_MAX ? usage[code] : 0;
    if (!u) return;
    int at = -1;
    for (int i = 0; i < 6; i++) if (kbkeys[i] == u) at = i;
    if (down && at < 0) {
      for (int i = 0; i < 6; i++) if (!kbkeys[i]) { kbkeys[i] = u; break; }
    } else if (!down && at >= 0) {
      kbkeys[at] = 0;
    }
  }
  hid_keyboard();
}

static void hid_release_all(void) {
  kbmod = 0;
  memset(kbkeys, 0, sizeof kbkeys);
  hid_keyboard();
  mbtn = 0; mdx = mdy = mwheel = 0;
  hid_mouse();
}

static int hid_open(const char *path) {
  lastopen = now_ms();
  int fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) { fprintf(stderr, "kiosk-keys: %s: %s\n", path, strerror(errno)); return -1; }
  struct termios t;
  if (tcgetattr(fd, &t) != 0) { close(fd); return -1; }
  cfmakeraw(&t);
  cfsetspeed(&t, B9600);
  t.c_cflag |= CLOCAL | CREAD;
  t.c_cflag &= ~CRTSCTS;
  if (tcsetattr(fd, TCSANOW, &t) != 0) { close(fd); return -1; }
  return fd;
}

static void desktop(char *cmd, char *arg) {
  pid_t pid;
  char *argv[] = { "kiosk-desktop", cmd, arg, NULL };
  if (posix_spawnp(&pid, "kiosk-desktop", NULL, NULL, argv, environ) != 0)
    fprintf(stderr, "kiosk-keys: could not run kiosk-desktop %s\n", cmd);
}

/* kiosk-desktop poke: wake the screen if it sleeps, restart the idle timer. */
static void poke(void) {
  desktop("poke", NULL);
  lastpoke = now_ms();
}

/* Ctrl+Shift+digit on a CH9329 desktop: the face shortcuts, see above.
 * Returns 1 if the key was taken. */
static int shortcut(unsigned code) {
  if (!(physmod & 0x11) || !(physmod & 0x22) || (physmod & 0xcc)) return 0;
  if (code == KEY_0) { desktop("reload", NULL); return 1; }
  if (code < KEY_1 || code > KEY_9) return 0;
  char n[2] = { (char)('1' + code - KEY_1), 0 };
  desktop("goto", n);
  return 1;
}

/* Input meant for the CH9329. Returns 0 if it must be swallowed: the screen
 * was asleep, this input only wakes it. */
static int hid_activity(void) {
  if (access(asleep, F_OK) == 0) {
    if (now_ms() - lastpoke > 1000) poke();
    return 0;
  }
  if (now_ms() - lastpoke > 30000) poke();
  return 1;
}

/* Follow kiosk-desktop: does the desktop shown have a CH9329? */
static void route(const char *mglob, dev_t exclude) {
  char want[256] = "";
  if (hidfile) {
    FILE *f = fopen(hidfile, "r");
    if (f) {
      if (fgets(want, sizeof want, f)) want[strcspn(want, "\n")] = 0;
      fclose(f);
    }
  }
  int on = hidfd >= 0 || hidpath[0];
  if (on && strcmp(want, hidpath) == 0) {
    /* the adapter back after a USB hiccup: tried again every 2 s, not at
     * every turn of the loop */
    if (hidfd < 0 && want[0] && now_ms() - lastopen > 2000) hidfd = hid_open(want);
    return;
  }
  if (on) {  /* leaving: nothing stays pressed on the other side */
    hid_release_all();
    if (hidfd >= 0) close(hidfd);
    hidfd = -1;
    hidpath[0] = 0;
    release_mice();
    fprintf(stderr, "kiosk-keys: back to the compositor\n");
  }
  if (want[0]) {  /* entering: the compositor lets go of what it holds */
    for (int i = 0; i < ndevs; i++) release_held(i);
    snprintf(hidpath, sizeof hidpath, "%s", want);
    hidfd = hid_open(hidpath);
    kbmod = 0; memset(kbkeys, 0, sizeof kbkeys); mbtn = 0;
    scan_mice(mglob, exclude);
    fprintf(stderr, "kiosk-keys: keyboard and mice to %s\n", hidpath);
  }
}

/* A keyboard gone (unplugged, or the USB switch went to another machine):
 * release what it held, or a Ctrl would stay down in the kiosk. */
static void drop(int i) {
  fprintf(stderr, "kiosk-keys: %s is gone\n", devs[i].path);
  if (hidpath[0]) { kbmod = 0; memset(kbkeys, 0, sizeof kbkeys); hid_keyboard(); }
  else release_held(i);
  physmod = 0;
  close(devs[i].fd);
  devs[i] = devs[--ndevs];
}

int main(int argc, char **argv) {
  if (argc != 4 && argc != 6) {
    fprintf(stderr, "usage: kiosk-keys <glob> <exclude> <xkb-options> [<mouse-glob> <hid-file>]\n");
    return 2;
  }
  struct stat ex;
  dev_t exclude = stat(argv[2], &ex) == 0 ? ex.st_rdev : (dev_t)-1;
  const char *mglob = argc == 6 ? argv[4] : NULL;
  if (argc == 6) {
    hidfile = argv[5];
    snprintf(asleep, sizeof asleep, "%s", hidfile);
    char *slash = strrchr(asleep, '/');
    if (slash) snprintf(slash + 1, sizeof asleep - (size_t)(slash + 1 - asleep), "asleep");
  }
  signal(SIGCHLD, SIG_IGN);  /* no zombies from poke */

  struct wl_display *display = wl_display_connect(NULL);
  if (!display) { fprintf(stderr, "kiosk-keys: no Wayland display\n"); return 1; }
  struct wl_registry *registry = wl_display_get_registry(display);
  wl_registry_add_listener(registry, &registry_listener, NULL);
  wl_display_roundtrip(display);
  if (!seat || !manager) {
    fprintf(stderr, "kiosk-keys: the compositor offers no virtual keyboard\n");
    return 1;
  }
  kbd = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(manager, seat);

  char options[512];
  snprintf(options, sizeof options, "%s", argv[3]);
  struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
  struct xkb_rule_names names = { "evdev", "pc105", "us", "", options };
  struct xkb_keymap *keymap = xkb_keymap_new_from_names(ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
  if (!keymap) { fprintf(stderr, "kiosk-keys: bad keymap (%s)\n", options); return 1; }
  char *text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
  size_t size = strlen(text) + 1;
  int kfd = memfd_create("kiosk-keys-keymap", MFD_CLOEXEC);
  if (kfd < 0 || write(kfd, text, size) != (ssize_t)size) { perror("kiosk-keys: keymap"); return 1; }
  zwp_virtual_keyboard_v1_keymap(kbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, kfd, size);
  wl_display_roundtrip(display);
  close(kfd);
  free(text);
  state = xkb_state_new(keymap);
  xkb_mod_index_t m3 = xkb_keymap_mod_get_index(keymap, "Mod3");
  if (m3 != XKB_MOD_INVALID) mod3 = 1u << m3;
  const xkb_keysym_t *caps;
  capsctrl = xkb_keymap_key_get_syms_by_level(keymap, KEY_CAPSLOCK + 8, 0, 0, &caps) == 1 &&
             caps[0] == XKB_KEY_Control_L;
  if (capsctrl) fprintf(stderr, "kiosk-keys: Caps Lock is a Ctrl\n");

  time_t last_scan = 0;
  for (;;) {
    if (time(NULL) - last_scan >= 2) {
      scan(argv[1], exclude);
      if (hidpath[0]) scan_mice(mglob, exclude);
      last_scan = time(NULL);
    }
    route(mglob, exclude);

    /* wayland, keyboards, mice, the adapter (its acknowledgements are read
     * and dropped, or the tty buffer would fill) */
    struct pollfd pfd[1 + 2 * MAXDEV + 1];
    int n = 0, kbase, mbase, polled_hidfd = hidfd;
    unsigned polled_micegen = micegen;
    pfd[n].fd = wl_display_get_fd(display); pfd[n++].events = POLLIN;
    kbase = n;
    for (int i = 0; i < ndevs; i++) { pfd[n].fd = devs[i].fd; pfd[n++].events = POLLIN; }
    mbase = n;
    for (int i = 0; i < nmice; i++) { pfd[n].fd = mice[i].fd; pfd[n++].events = POLLIN; }
    int hidslot = -1;
    if (hidfd >= 0) { hidslot = n; pfd[n].fd = hidfd; pfd[n++].events = POLLIN; }

    /* a mouse move held back by the rate limit (9600 bauds: about 85
     * frames a second) goes out when its turn comes */
    int timeout = 2000;
    if (mpending) {
      uint32_t since = now_ms() - mlast;
      timeout = since >= 15 ? 0 : (int)(15 - since);
    }

    while (wl_display_prepare_read(display) != 0) wl_display_dispatch_pending(display);
    wl_display_flush(display);
    int r = poll(pfd, n, timeout);
    if (r < 0 && errno != EINTR) { wl_display_cancel_read(display); perror("kiosk-keys: poll"); return 1; }
    if (r > 0 && (pfd[0].revents & POLLIN)) {
      if (wl_display_read_events(display) != 0) { fprintf(stderr, "kiosk-keys: compositor gone\n"); return 0; }
      wl_display_dispatch_pending(display);
    } else {
      wl_display_cancel_read(display);
    }
    if (pfd[0].revents & (POLLHUP | POLLERR)) { fprintf(stderr, "kiosk-keys: compositor gone\n"); return 0; }

    /* The face may have changed while poll waited: keys typed right after a
     * switch must go to the right side. The keyboards keep their slots
     * (route never adds or removes one); the mice and the adapter may not,
     * so their results are only read if they are still the ones polled. */
    if (r > 0) route(mglob, exclude);

    if (hidslot >= 0 && hidfd >= 0 && hidfd == polled_hidfd && (pfd[hidslot].revents & (POLLIN | POLLERR | POLLHUP))) {
      unsigned char junk[64];
      ssize_t got = read(hidfd, junk, sizeof junk);
      if (got == 0 || (got < 0 && errno != EAGAIN)) {
        fprintf(stderr, "kiosk-keys: %s is gone\n", hidpath);
        close(hidfd);
        hidfd = -1;
      }
    }

    for (int i = ndevs - 1; i >= 0; i--) {
      if (!(pfd[kbase + i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
      struct input_event ev[64];
      ssize_t got = read(devs[i].fd, ev, sizeof ev);
      if (got < 0 && errno == EAGAIN) continue;
      if (got <= 0) { drop(i); continue; }  /* unplugged, or the switch went elsewhere */
      for (size_t k = 0; k < (size_t)got / sizeof ev[0]; k++) {
        if (ev[k].type != EV_KEY || ev[k].value == 2) continue;  /* clients repeat keys themselves */
        unsigned char bit = modbit(ev[k].code);
        if (bit) { if (ev[k].value) physmod |= bit; else physmod &= ~bit; }
        if (hidpath[0]) {
          if (ev[k].value == 1 && shortcut(ev[k].code)) continue;
          if (hid_activity() || ev[k].value == 0) hid_key(ev[k].code, ev[k].value == 1);
        } else {
          key(i, ev[k].code, ev[k].value == 1);
        }
      }
    }

    for (int i = polled_micegen == micegen ? nmice - 1 : -1; i >= 0; i--) {
      if (!(pfd[mbase + i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
      struct input_event ev[64];
      ssize_t got = read(mice[i].fd, ev, sizeof ev);
      if (got < 0 && errno == EAGAIN) continue;
      if (got <= 0) { close(mice[i].fd); mice[i] = mice[--nmice]; continue; }  /* unplugged */
      for (size_t k = 0; k < (size_t)got / sizeof ev[0]; k++) {
        struct input_event *e = &ev[k];
        if (e->type == EV_REL) {
          if (e->code == REL_X) mdx += e->value;
          else if (e->code == REL_Y) mdy += e->value;
          else if (e->code == REL_WHEEL) mwheel += e->value;
          else continue;
          mpending = 1;
        } else if (e->type == EV_KEY && e->value != 2) {
          unsigned char b = e->code == BTN_LEFT ? 1 : e->code == BTN_RIGHT ? 2 : e->code == BTN_MIDDLE ? 4 : 0;
          if (!b) continue;
          if (!hid_activity() && e->value) continue;
          if (e->value) mbtn |= b; else mbtn &= ~b;
          hid_mouse();  /* a click goes at once, with the motion before it */
        }
      }
    }
    if (mpending && now_ms() - mlast >= 15) {
      if (hid_activity()) hid_mouse();
      else { mdx = mdy = mwheel = 0; mpending = 0; }
    }
    wl_display_flush(display);
  }
}
