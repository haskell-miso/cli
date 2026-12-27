/*
 * A small static file server for miso serve and miso dev.
 *
 * Single threaded: miso calls miso_serve_poll, which handles what is ready
 * (with select) and returns, so the caller can watch the sources between
 * polls.  A connection is read only once its request has arrived: browsers
 * open connections ahead of time (preconnect) and may send nothing on them
 * for seconds, and reading one of those at once would stop the server, and
 * miso dev's rebuilds, until the browser gave up on it.  In dev mode HTML pages get a script (in <head>, before the app
 * runs) that polls /__miso/version, a number that miso_serve_reload
 * increases, and reloads the page when it changes.  Polling, unlike a held
 * connection, also reaches a page opened during a build, or one whose
 * connection dropped.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <time.h>
#include <sys/types.h>
#include <sys/stat.h>
#include "serve.h"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
typedef SOCKET sock_t;
#define CLOSE closesocket
#define BAD_SOCK INVALID_SOCKET
#else
#include <unistd.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <arpa/inet.h>
typedef int sock_t;
#define CLOSE close
#define BAD_SOCK (-1)
#endif

static sock_t listener = BAD_SOCK;

/* Accepted connections whose request has not arrived yet, and when each
 * was accepted: one that stays silent for IDLE_SECONDS is closed. */
#define MAX_PENDING 64
#define IDLE_SECONDS 30
static sock_t pending[MAX_PENDING];
static time_t pending_since[MAX_PENDING];
static int npending;
static char root[1024];
static int dev_mode;
static long build_version;

static const char reload_script[] =
  "<script>(function () { var v = null; setInterval(function () {"
  " fetch('/__miso/version', { cache: 'no-store' }).then(function (r) { return r.text(); })"
  ".then(function (t) { if (v === null) v = t; else if (t !== v) { console.log('miso dev: reloading'); location.reload(); } })"
  ".catch(function () {}); }, 500); })();</script>";

static const char *mime(const char *path) {
  const char *dot = strrchr(path, '.');
  if (!dot) return "application/octet-stream";
  if (!strcmp(dot, ".html")) return "text/html; charset=utf-8";
  if (!strcmp(dot, ".js") || !strcmp(dot, ".mjs")) return "text/javascript; charset=utf-8";
  if (!strcmp(dot, ".css")) return "text/css; charset=utf-8";
  if (!strcmp(dot, ".wasm")) return "application/wasm";
  if (!strcmp(dot, ".json")) return "application/json";
  if (!strcmp(dot, ".svg")) return "image/svg+xml";
  if (!strcmp(dot, ".png")) return "image/png";
  if (!strcmp(dot, ".jpg") || !strcmp(dot, ".jpeg")) return "image/jpeg";
  if (!strcmp(dot, ".gif")) return "image/gif";
  if (!strcmp(dot, ".ico")) return "image/x-icon";
  if (!strcmp(dot, ".txt")) return "text/plain; charset=utf-8";
  return "application/octet-stream";
}

static void send_all(sock_t s, const char *buf, size_t n) {
  while (n > 0) {
    int k = send(s, buf, (int)n, 0);
    if (k <= 0) return;
    buf += k;
    n -= (size_t)k;
  }
}

static void respond(sock_t s, const char *status, const char *type, const char *body, size_t len) {
  char head[512];
  int h = snprintf(head, sizeof head,
                   "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %lu\r\n"
                   "Cache-Control: no-cache\r\nConnection: close\r\n\r\n",
                   status, type, (unsigned long)len);
  send_all(s, head, (size_t)h);
  if (body) send_all(s, body, len);
}

static char *read_file(const char *path, size_t *len) {
  FILE *f = fopen(path, "rb");
  char *buf;
  long n;
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n < 0) { fclose(f); return NULL; }   /* not a regular file */
  buf = malloc((size_t)n + sizeof reload_script + 1);
  if (buf && fread(buf, 1, (size_t)n, f) != (size_t)n) { free(buf); buf = NULL; }
  fclose(f);
  *len = (size_t)n;
  return buf;
}

/* Put the reload script before </head> (so it runs before the app), or at the start. */
static void inject(char *buf, size_t *len) {
  size_t sl = sizeof reload_script - 1, at = 0, i;
  buf[*len] = 0;
  for (i = 0; i + 7 <= *len; i++)
    if (!strncmp(buf + i, "</head>", 7) || !strncmp(buf + i, "</HEAD>", 7)) { at = i; break; }
  memmove(buf + at + sl, buf + at, *len - at);
  memcpy(buf + at, reload_script, sl);
  *len += sl;
}

static int is_dir(const char *p) {
  struct stat st;
  return stat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR;
}

static void handle(sock_t s) {
  char req[4096], path[2048], file[4096];
  int n = recv(s, req, sizeof req - 1, 0), i, j;
  char *buf;
  size_t len;
  if (n <= 0) { CLOSE(s); return; }
  req[n] = 0;
  if (strncmp(req, "GET ", 4) && strncmp(req, "HEAD ", 5)) {
    respond(s, "405 Method Not Allowed", "text/plain", "method not allowed\n", 19);
    CLOSE(s);
    return;
  }
  /* the path, without the query, %-decoded */
  for (i = strchr(req, ' ') - req + 1, j = 0; req[i] && req[i] != ' ' && req[i] != '?' && j < (int)sizeof path - 1; i++) {
    if (req[i] == '%' && req[i + 1] && req[i + 2]) {
      char hex[3] = { req[i + 1], req[i + 2], 0 };
      path[j++] = (char)strtol(hex, NULL, 16);
      i += 2;
    } else {
      path[j++] = req[i];
    }
  }
  path[j] = 0;

  if (dev_mode && !strcmp(path, "/__miso/version")) {
    char body[32];
    int n = snprintf(body, sizeof body, "%ld", build_version);
    respond(s, "200 OK", "text/plain", body, (size_t)n);
    CLOSE(s);
    return;
  }
  if (strstr(path, "..") || path[0] != '/') {
    respond(s, "403 Forbidden", "text/plain", "forbidden\n", 10);
    CLOSE(s);
    return;
  }
  snprintf(file, sizeof file, "%s%s", root, path);
  if (is_dir(file)) {
    size_t l = strlen(file);
    snprintf(file + l, sizeof file - l, "%sindex.html", file[l - 1] == '/' ? "" : "/");
  }
  buf = read_file(file, &len);
  if (!buf) {
    respond(s, "404 Not Found", "text/plain", "not found\n", 10);
  } else {
    const char *type = mime(file);
    if (dev_mode && !strncmp(type, "text/html", 9)) inject(buf, &len);
    if (!strncmp(req, "HEAD ", 5)) respond(s, "200 OK", type, NULL, len);
    else respond(s, "200 OK", type, buf, len);
    free(buf);
  }
  CLOSE(s);
}

/* Start serving dir on 127.0.0.1:port.  0 on success. */
int miso_serve_start(const char *dir, int port, int dev) {
  struct sockaddr_in addr;
  int one = 1;
#ifdef _WIN32
  WSADATA wsa;
  if (WSAStartup(MAKEWORD(2, 2), &wsa)) return -1;
#else
  signal(SIGPIPE, SIG_IGN);       /* a closed page must not stop the server */
#endif
  snprintf(root, sizeof root, "%s", dir);
  dev_mode = dev;
  listener = socket(AF_INET, SOCK_STREAM, 0);
  if (listener == BAD_SOCK) return -1;
  setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, (const char *)&one, sizeof one);
  memset(&addr, 0, sizeof addr);
  addr.sin_family = AF_INET;
  addr.sin_port = htons((unsigned short)port);
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (bind(listener, (struct sockaddr *)&addr, sizeof addr) || listen(listener, 32)) {
    CLOSE(listener);
    listener = BAD_SOCK;
    return -1;
  }
  return 0;
}

static void drop_pending(int i) {
  pending[i] = pending[--npending];
  pending_since[i] = pending_since[npending];
}

/* Handle the requests that come within ms milliseconds: accept new
 * connections, and answer those whose request has arrived. */
void miso_serve_poll(int ms) {
  fd_set fds;
  struct timeval tv;
  int i, first = 1;
  if (listener == BAD_SOCK) return;
  for (;;) {
    sock_t top = listener;
    time_t now = time(NULL);
    /* close the connections that never sent a request */
    for (i = npending - 1; i >= 0; i--)
      if (now - pending_since[i] > IDLE_SECONDS) { CLOSE(pending[i]); drop_pending(i); }
    FD_ZERO(&fds);
    FD_SET(listener, &fds);
    for (i = 0; i < npending; i++) {
      FD_SET(pending[i], &fds);
      if (pending[i] > top) top = pending[i];
    }
    /* wait ms the first time; then take what is ready, without waiting */
    tv.tv_sec = first ? ms / 1000 : 0;
    tv.tv_usec = first ? (ms % 1000) * 1000 : 0;
    first = 0;
    if (select((int)top + 1, &fds, NULL, NULL, &tv) <= 0) return;
    for (i = npending - 1; i >= 0; i--)
      if (FD_ISSET(pending[i], &fds)) {
        sock_t s = pending[i];
        drop_pending(i);
        handle(s);
      }
    if (FD_ISSET(listener, &fds)) {
      sock_t s = accept(listener, NULL, NULL);
      if (s != BAD_SOCK) {
        if (npending == MAX_PENDING) { CLOSE(pending[0]); drop_pending(0); }
        pending[npending] = s;
        pending_since[npending] = time(NULL);
        npending++;
      }
    }
  }
}

/*
 * Quit on Ctrl-C at once.  The MicroHs runtime's handler only notes the
 * signal, for the program to see when it next switches threads, which a
 * server waiting in select seldom does: it took seconds to stop.
 */
void miso_quit_on_ctrl_c(void) {
  signal(SIGINT, SIG_DFL);
}

/* Tell the pages to reload (they poll /__miso/version). */
void miso_serve_reload(void) {
  build_version++;
}

/* The modification time of a file (seconds), or -1. */
long miso_mtime(const char *path) {
  struct stat st;
  if (stat(path, &st)) return -1;
  return (long)st.st_mtime;
}

/*
 * Running a build while serving: miso dev starts the build with
 * miso_spawn and polls the server until miso_child_done says it finished.
 * (MSYS2 is POSIX here: _WIN32 is not defined there.)
 */
#ifndef _WIN32
#include <sys/wait.h>
#include <sys/time.h>
#include <sys/ioctl.h>

/* Run a shell command in the background; its pid, or -1. */
long miso_spawn(const char *cmd) {
  pid_t pid = fork();
  if (pid == 0) {
    execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
    _exit(127);
  }
  return (long)pid;
}

/* -1 while the command runs, then its exit code. */
int miso_child_done(long pid) {
  int st;
  pid_t r = waitpid((pid_t)pid, &st, WNOHANG);
  if (r == 0) return -1;
  if (r < 0) return 1;
  return WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}

/*
 * A server that runs for as long as miso dev does (Lynx's rspeedy dev).  It
 * is in a process group of its own, which is stopped when miso exits, or is
 * stopped itself (Ctrl-C, kill): a shell command is more than one process,
 * and one that was left behind would keep its port.
 */
static pid_t server_pid;

static void stop_server(void) {
  if (server_pid > 0) kill(-server_pid, SIGTERM);
  server_pid = 0;
}

static void stop_server_and_quit(int sig) {
  stop_server();
  signal(sig, SIG_DFL);
  raise(sig);
}

/* Run a shell command as that server; its pid, or -1. */
long miso_spawn_server(const char *cmd) {
  pid_t pid = fork();
  if (pid == 0) {
    setpgid(0, 0);
    execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
    _exit(127);
  }
  if (pid > 0) {
    setpgid(pid, pid);
    server_pid = pid;
    atexit(stop_server);
    signal(SIGINT, stop_server_and_quit);
    signal(SIGTERM, stop_server_and_quit);
    signal(SIGHUP, stop_server_and_quit);
    signal(SIGQUIT, stop_server_and_quit);
    signal(SIGPIPE, stop_server_and_quit);
  }
  return (long)pid;
}

/* Milliseconds, for timing builds. */
long miso_now_ms(void) {
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

/* The width of the terminal on stdout, or 80. */
int miso_term_cols(void) {
  struct winsize ws;
  if (ioctl(1, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0) return ws.ws_col;
  return 80;
}

/* Write stdout a line at a time, also to a file (the build log that
 * miso dev shows a glimpse of while it builds); C buffers it in blocks. */
void miso_line_buffered(void) {
  setvbuf(stdout, NULL, _IOLBF, BUFSIZ);
}
#endif
