/**
 * Expose a RadioSim's CAT port as a POSIX pseudo-terminal for real CAT clients.
 *
 * A wall-clock timer paces the simulator against real time, because clients
 * such as Hamlib's `rigctl` enforce wall-clock timeouts. It moves bytes
 * between the PTY and MAIN SCI4 in both directions, so the client sees what
 * it would see on the radio's USB CAT port (without baud-rate timing).
 *
 * Zero external dependencies and zero Python: uses a tiny POSIX.1-2008 C99
 * PTY relay compiled on-demand with the host C compiler (`$CC` or `cc`) and
 * cached in `os.tmpdir()`.
 *
 *   const port = await CatPty.open(sim);
 *   try {
 *     // connect rigctl or any serial client to port.path
 *   } finally {
 *     await port.close();
 *   }
 */

import { spawn, spawnSync, type ChildProcess } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { existsSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Readable } from "node:stream";
import type { RadioSimLike } from "./radiosim.ts";

export const POSIX_ONLY = process.platform !== "win32";

export interface CatPtyOptions {
  /** Simulated milliseconds to advance per wall-clock tick (default 5). */
  readonly stepMs?: number;
  /** Simulation speed multiplier relative to wall clock (default 1.0). */
  readonly speed?: number;
}

const PTY_BRIDGE_C = `#define _XOPEN_SOURCE 600
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <termios.h>
#include <unistd.h>

static int write_all(int fd, const unsigned char *buf, size_t len) {
  while (len > 0) {
    ssize_t n = write(fd, buf, len);
    if (n < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    buf += (size_t)n;
    len -= (size_t)n;
  }
  return 0;
}

int main(void) {
  int master = posix_openpt(O_RDWR | O_NOCTTY);
  if (master < 0) {
    perror("posix_openpt");
    return 1;
  }
  if (grantpt(master) != 0 || unlockpt(master) != 0) {
    perror("grantpt/unlockpt");
    close(master);
    return 1;
  }
  const char *slave_name = ptsname(master);
  if (slave_name == NULL) {
    perror("ptsname");
    close(master);
    return 1;
  }
  int slave = open(slave_name, O_RDWR | O_NOCTTY);
  if (slave < 0) {
    perror("open slave");
    close(master);
    return 1;
  }

  struct termios attrs;
  if (tcgetattr(slave, &attrs) != 0) {
    perror("tcgetattr");
    close(slave);
    close(master);
    return 1;
  }
  /* Standard POSIX raw mode with echo disabled. */
  attrs.c_iflag &= (tcflag_t)~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON);
  attrs.c_oflag &= (tcflag_t)~OPOST;
  attrs.c_lflag &= (tcflag_t)~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
  attrs.c_cflag &= (tcflag_t)~(CSIZE | PARENB);
  attrs.c_cflag |= CS8;
  attrs.c_cc[VMIN] = 1;
  attrs.c_cc[VTIME] = 0;
  if (tcsetattr(slave, TCSANOW, &attrs) != 0) {
    perror("tcsetattr");
    close(slave);
    close(master);
    return 1;
  }

  size_t name_len = strlen(slave_name);
  if (write_all(3, (const unsigned char *)slave_name, name_len) != 0 ||
      write_all(3, (const unsigned char *)"\\n", 1) != 0) {
    perror("write fd 3");
    close(slave);
    close(master);
    return 1;
  }
  close(3);

  unsigned char buf[512];
  for (;;) {
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(master, &rfds);
    FD_SET(0, &rfds);
    int maxfd = master > 0 ? master : 0;
    int rc = select(maxfd + 1, &rfds, NULL, NULL, NULL);
    if (rc < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (FD_ISSET(master, &rfds)) {
      ssize_t n = read(master, buf, sizeof(buf));
      if (n > 0) {
        if (write_all(1, buf, (size_t)n) != 0) break;
      } else if (n < 0 && errno != EINTR && errno != EAGAIN && errno != EIO) {
        break;
      }
    }
    if (FD_ISSET(0, &rfds)) {
      ssize_t n = read(0, buf, sizeof(buf));
      if (n <= 0) {
        if (n < 0 && errno == EINTR) continue;
        break;
      }
      if (write_all(master, buf, (size_t)n) != 0) break;
    }
  }

  close(slave);
  close(master);
  return 0;
}
`;

let cachedBridgePath: string | null = null;

function ensurePtyBridgeBinary(): string {
  if (cachedBridgePath && existsSync(cachedBridgePath)) {
    return cachedBridgePath;
  }
  const digest = createHash("sha256").update(PTY_BRIDGE_C).digest("hex").slice(0, 16);
  const binPath = join(tmpdir(), `ft891-cat-pty-bridge-${digest}`);
  if (existsSync(binPath)) {
    try {
      if (statSync(binPath).isFile()) {
        cachedBridgePath = binPath;
        return binPath;
      }
    } catch {
      // Fall through to recompile.
    }
  }

  const tag = `${process.pid}-${randomBytes(4).toString("hex")}`;
  const srcPath = join(tmpdir(), `ft891-cat-pty-bridge-${tag}.c`);
  const tmpBin = join(tmpdir(), `ft891-cat-pty-bridge-${tag}.bin`);
  const cc = (process.env.CC ?? "").trim() || "cc";
  try {
    writeFileSync(srcPath, PTY_BRIDGE_C, "utf8");
    const res = spawnSync(cc, ["-std=c99", "-O2", "-Wall", "-Wextra", "-Werror", srcPath, "-o", tmpBin], {
      encoding: "utf8",
    });
    if (res.error) {
      throw new Error(`CatPty requires a host C compiler (${cc}): ${res.error.message}`);
    }
    if (res.status !== 0) {
      throw new Error(`failed to compile CatPty POSIX bridge (${cc}):\n${res.stderr}`);
    }
    renameSync(tmpBin, binPath);
  } finally {
    rmSync(srcPath, { force: true });
    rmSync(tmpBin, { force: true });
  }
  cachedBridgePath = binPath;
  return binPath;
}

/** Serve a `RadioSim`'s CAT port on a POSIX PTY until closed. */
export class CatPty {
  readonly sim: RadioSimLike;
  readonly path: string;
  readonly #bridge: ChildProcess;
  readonly #stepMs: number;
  readonly #speed: number;
  readonly #sentChunks: Buffer[] = [];
  readonly #receivedChunks: Buffer[] = [];
  #pending: Buffer = Buffer.alloc(0);
  #timer: ReturnType<typeof setTimeout> | null = null;
  #stopped = false;
  #closed = false;
  #error: unknown = null;

  private constructor(
    sim: RadioSimLike,
    path: string,
    bridge: ChildProcess,
    stepMs: number,
    speed: number,
  ) {
    this.sim = sim;
    this.path = path;
    this.#bridge = bridge;
    this.#stepMs = stepMs;
    this.#speed = speed;

    bridge.stdout!.on("data", (chunk: Buffer) => {
      this.#pending = this.#pending.length === 0 ? chunk : Buffer.concat([this.#pending, chunk]);
    });

    const startWallMs = performance.now();
    let simMs = 0;
    const tick = (): void => {
      if (this.#stopped) return;
      try {
        if (this.#pending.length > 0) {
          const taken = this.sim.catWrite(this.#pending);
          if (taken > 0) {
            this.#sentChunks.push(Buffer.from(this.#pending.subarray(0, taken)));
            this.#pending = this.#pending.subarray(taken);
          }
        }
        this.sim.stepMs(this.#stepMs);
        simMs += this.#stepMs;
        const out = this.sim.catRead(512);
        if (out.length > 0) {
          const buf = Buffer.from(out);
          this.#receivedChunks.push(buf);
          if (!this.#bridge.stdin!.destroyed) {
            this.#bridge.stdin!.write(buf);
          }
        }
        const lagMs = simMs / this.#speed - (performance.now() - startWallMs);
        this.#timer = setTimeout(tick, Math.max(0, Math.round(lagMs)));
      } catch (err) {
        this.#error = err;
        this.#stopped = true;
      }
    };
    this.#timer = setTimeout(tick, 0);
  }

  static async open(sim: RadioSimLike, options: CatPtyOptions = {}): Promise<CatPty> {
    const stepMs = options.stepMs ?? 5;
    const speed = options.speed ?? 1.0;
    if (!Number.isFinite(stepMs) || stepMs <= 0) {
      throw new RangeError("stepMs must be > 0");
    }
    if (!Number.isFinite(speed) || speed <= 0) {
      throw new RangeError("speed must be > 0");
    }
    if (!POSIX_ONLY) {
      throw new Error("CatPty is supported on POSIX platforms only");
    }

    const bridgeBin = ensurePtyBridgeBinary();
    const bridge = spawn(bridgeBin, [], {
      stdio: ["pipe", "pipe", "pipe", "pipe"],
    });
    const pathStream = bridge.stdio[3] as Readable;
    const ttyPath = await new Promise<string>((resolve, reject) => {
      let buf = "";
      let errBuf = "";
      bridge.stderr!.on("data", (d: Buffer) => {
        errBuf += d.toString("utf8");
      });
      pathStream.on("data", (d: Buffer) => {
        buf += d.toString("utf8");
        const nl = buf.indexOf("\n");
        if (nl >= 0) {
          resolve(buf.slice(0, nl).trim());
        }
      });
      bridge.once("error", reject);
      bridge.once("exit", code => {
        if (!buf.includes("\n")) {
          reject(new Error(`CAT PTY bridge exited early (${code}): ${errBuf.trim()}`));
        }
      });
    });
    return new CatPty(sim, ttyPath, bridge, stepMs, speed);
  }

  /** Bytes sent from client -> radio as accepted by SCI4. */
  get sent(): Buffer {
    return Buffer.concat(this.#sentChunks);
  }

  /** Bytes sent from radio -> client. */
  get received(): Buffer {
    return Buffer.concat(this.#receivedChunks);
  }

  /** Read MAIN RAM bytes while synchronized with the single-threaded event loop. */
  readMainRamBytes(addr: number, length: number): Uint8Array {
    return this.sim.readMainRamBytes(addr, length);
  }

  async close(): Promise<void> {
    if (this.#closed) return;
    this.#closed = true;
    this.#stopped = true;
    if (this.#timer !== null) {
      clearTimeout(this.#timer);
      this.#timer = null;
    }
    const exitPromise = new Promise<void>(resolve => {
      if (this.#bridge.exitCode !== null || this.#bridge.signalCode !== null) {
        resolve();
        return;
      }
      const killTimer = setTimeout(() => {
        this.#bridge.kill("SIGKILL");
      }, 5000);
      this.#bridge.once("exit", () => {
        clearTimeout(killTimer);
        resolve();
      });
    });
    if (!this.#bridge.stdin!.destroyed) {
      this.#bridge.stdin!.end();
    }
    await exitPromise;
    if (this.#error !== null) {
      throw new Error("CAT PTY bridge failed", { cause: this.#error });
    }
  }

  async [Symbol.asyncDispose](): Promise<void> {
    await this.close();
  }
}
