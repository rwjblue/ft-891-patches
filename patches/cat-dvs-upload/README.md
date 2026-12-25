# USB CAT DVS Voice-Memory Upload & Readback (`cat-dvs-upload`)

> **STOP — HARDWARE CODEC GUARD (`DSP 02-05` / `CS4270` ONLY):**
> The DSP half of this patch targets **only** FT-891 radios running stock **DSP `02-05`** (`Menu 18-02 DSP VERSION == 02-05`, Cirrus Logic **`CS4270`** audio codec).
> It is **incompatible** with `V02-06` and rev-5 `V02-08` (`TLV320AIC3204`) hardware. Always confirm `Menu 18-02` displays `02-05` before building or flashing any DSP image.

> **Status: Simulator-verified (`cpu`, v0.1.3).** Verified by offline H8SX + C674x assembly, static pipeline-hazard (load/FP4/write-port) and EMIFA/NOR-write audits, IMA-ADPCM codec parity tests, solo + `ft891_scope` + `dsp-idle` `.dat` composition under the 128 KiB NOR ceiling, and full Tri-MCU `RadioSim` acceptance (CH1–CH5 erase, Raw bit-exact upload/readback/playback, Processed Speech Processor + TX EQ + Passband upload/readback/playback, TX-active and unpatched-DSP guards, zero SBL faults). Physical radio bench verification is pending — see [the bench checklist](bench-card.md) and [#241](https://github.com/rwjblue/ft-891-patches/issues/241).

## What it does

Stock FT-891 firmware only records DVS voice memories (`CH1`–`CH5`, up to 20 s each at 12 kHz 16-bit PCM) through the front-panel hand microphone (RJ-45). `cat-dvs-upload` lets you upload standard `.wav` audio clips directly to `CH1`–`CH5` and read existing channels back over the radio's existing single-cable USB CAT port:

- **Two recording modes (`P` default, `R` optional):**
  - **Processed (`P`, default):** Injects decoded 12 kHz PCM into the stock DSP transmit chain (`dsp_tx_proc_run_main` → `dsp_tx_eq_run` → `dsp_tx_passband_run` → `dsp_dvs_tx_run`) so uploaded voice clips get the **exact same TX Speech Processor, 3-band TX Parametric EQ, and TX Passband filter processing** as hand-mic DVS recording using the radio's live Menu settings.
  - **Raw (`R`):** Feeds decoded 12 kHz PCM directly into `dsp_dvs_tx_state_step` for bit-exact uploads of pre-mastered clips and automated SHA-256 verification.
- **Strictly clamped read-only flash readback:** Reads existing `CH1`–`CH5` contents (`[0x60180000, 0x60400000)`) via `LDHU` only for backup before overwriting and post-upload SHA-256 verification before transmitting.
- **Zero custom NOR flash write code:** Every NOR sector erase and write-to-buffer operation executes exclusively through unmodified stock DSP DVS routines (`dsp_dvs_flash_erase`, `dsp_dvs_tx_state_step`, `dsp_dvs_record_flush`). The static C674x build audit rejects any EMIFA store instruction, any reference below `0x60180000` (secondary bootloader), any direct write to `dsp_dvs_state`, and any direct call to stock NOR write primitives.
- **Clean CAT prefix (`DS01`):** Claims the unused stock rejected CAT stub `DS` (`cat_handler_table[25]` @ `0x019418`) without hooking `cat_command_poll`, keeping it completely disjoint from `ft891_scope`. Non-`DS01` commands (`DS;`, `DS00;`) fall through unchanged to the stock error stub (`?;`).
- **Standard-CAT wire format:** Streams 4-bit IMA-ADPCM audio in uppercase hex (`0-9A-F`) within the stock 51-byte CAT parameter limit (zero changes to `vector_rxi4` or stock CAT RX handling), with per-packet sequence numbers, XOR checksums, idempotent retransmit, and `dsp_tx_queue_count` backpressure.

## Host CLI (`dvs-upload.ts`)

`patches/cat-dvs-upload/dvs-upload.ts` uses Node 24 built-ins (zero external dependencies) for WAV loading/resampling/normalization, IMA-ADPCM coding, `DS01` framing, and POSIX serial CAT I/O:

```sh
# 1. Verify MAIN + DSP 02-05 cat-dvs-upload patches are installed and ready
node patches/cat-dvs-upload/dvs-upload.ts --port /dev/cu.SLAB_USBtoUART probe

# 2. Back up an existing channel before overwriting
node patches/cat-dvs-upload/dvs-upload.ts --port /dev/cu.SLAB_USBtoUART download --channel 1 backup_ch1.wav

# 3. Upload a WAV clip (any PCM sample rate / mono or stereo; auto-resampled to 12 kHz mono)
#    Default mode is Processed (matches hand-mic TX Speech Processor + EQ + Passband):
node patches/cat-dvs-upload/dvs-upload.ts --port /dev/cu.SLAB_USBtoUART upload --channel 1 cq_pota.wav --verify

#    Or Raw mode (bit-exact bypass for pre-mastered clips):
node patches/cat-dvs-upload/dvs-upload.ts --port /dev/cu.SLAB_USBtoUART upload --channel 1 cq_pota.wav --mode raw --verify

# 4. Erase a channel
node patches/cat-dvs-upload/dvs-upload.ts --port /dev/cu.SLAB_USBtoUART erase --channel 1
```

## Protocol summary (`DS01`)

| Command | Reply | Meaning |
| --- | --- | --- |
| `DS01I;` | `DS01I<rdy1><stat4><qfree2><txrx1><rb1>;` | Queue `0xF8` DSP status poll and return cached DSP cave signature (`rdy=1` when bit 15 set), upload mode/stage/ring count, MAIN→DSP queue headroom, TX state, and readback count. |
| `DS01E<1..5>;` | `DS01E<ch>;` | Erase channel via stock `0x47` (`0x0010 \| (ch-1)`). Refused (`?;`) during TX or without verified DSP cave. |
| `DS01S<1..5><P\|R>;` | `DS01S<ch><m>;` | Start upload in Processed (`P`) or Raw (`R`) mode: arms DSP cave (`0x78`), starts stock DVS recording (`0x47`), resets ADPCM decoder and sequence counter. |
| `DS01W<seq2><4*N hex><csum2>;` | `DS01W<seq2>O<qfree2>;` / `B<qfree2>;` / `Q;` / `E;` | Push `1..10` 16-bit IMA-ADPCM words (`4..40` samples) over UART0 `0x79`. `O` = accepted (or idempotent duplicate of `seq-1`), `B` = retry (queue busy), `Q` = sequence mismatch, `E` = hex/checksum error. |
| `DS01F;` | `DS01F0;` | Finish upload: triggers stock `0x47=0` DVS NOR flush and clears upload mode back to stock mic recording. |
| `DS01A;` | `DS01A0;` | Unconditional abort/reset back to stock idle. |
| `DS01R<1..5><off6>;` | `DS01R<ch><off6>;` | Request 8 halfwords (16 B) from DVS NOR `[0x000000, 0x07FFF0]` via clamped read-only `0xF9` polls. |
| `DS01G;` | `DS01G<32 hex>;` / `DS01GB;` | Fetch buffered 16-byte readback block (`DS01GB;` while still draining from DSP). |

## Stacking & compatibility

- **Targets:** MAIN `01-10` + DSP `02-05` (`CS4270` codec only). Zero PANEL or FRAM changes.
- **Requires:** None (standalone).
- **Conflicts:** None.
- **Stacks cleanly with `ft891_scope`, `dsp-idle`, `cessb`, and `voice-memory-repeat`:**
  - MAIN hooks (`0x019418`, `0x01F022`, `0x0203DE`) are completely disjoint from `ft891_scope` (`0x0192DB`, `0x01EF57`, `0x02031E`), `cessb` (`0x01FBE2`), and `voice-memory-repeat` (`0x0203FE`).
  - DSP hooks (`0x11804064`, `0x1180EBE0`, `0x1180EC70`), L2 RAM (`0x11838000..0x1183847F`), and L2 cave (`0x11836900..0x11836D3F`) are completely disjoint from `ft891_scope` (`0x1180EB24`, `0x1183A000..0x1183C3FF`, `0x1183F000..0x1183FFFF`), `ft891_eq` (`0x1183A000..0x1183FE60`), `dsp-idle` (`0x1180928C`, `0x11809294`, `0x11812ED0..F68`, `0x11815170`, `0x11836700..0x1183681F`), and `cessb` (`0x1180A6CC`, `0x11815C70`, `0x11839000..0x11839CFF`, `0x11836000..0x1183665F`).
  - Full 4-way `ft891_scope` + `dsp-idle` + `cat-dvs-upload` + `cessb` DSP `.dat` is **131,020 B** (`52 B` headroom under the `131,072 B` 2-sector NOR ceiling).
- **Safe if only MAIN is flashed:** Without the matching DSP `02-05` patch, `0xF8` returns `0x0000` (bit 15 = 0), so `DS01I` reports `ready=0` and `DS01E`/`DS01S`/`DS01R` refuse cleanly with `?;`.

## Resource footprint

| Resource | Usage | Notes |
| --- | --- | --- |
| MAIN `01-10` cave | `0x53000`–`0x53633` (`1,588 B`) | `DS01` CAT handler + DSP poll TX/RX hooks. |
| MAIN `01-10` hooks | `0x019418` (`ptr`), `0x01F022` (`jmp`), `0x0203DE` (`jmp`) | Unused `DS` CAT slot + 1-byte poll `0xF8`/`0xF9` TX/RX capture. |
| MAIN RAM | `0xFF9600`–`0xFF9617` (`24 B`) | Volatile poll status, sequence state, and 16-byte readback staging buffer. |
| DSP `02-05` hooks | `0x11804064`, `0x1180EBE0`, `0x1180EC70` (`CALLP \|\|`) | Preserves parallel `p`-bit at all 3 sites. |
| DSP L2 cave | `0x11836900`–`0x11836D3F` (`1,088 B`) | UART0 `0x78`/`0x79`/`0xF8`/`0xF9` + INT5 recording hook + IMA-ADPCM step table. |
| DSP L2 RAM | `0x11838000`–`0x1183847F` (`1,152 B`) | 512-sample lock-free SPSC PCM ring (`1,024 B`) + control/scratch block (`128 B`). |
| PANEL / FRAM | `0 B` | Zero PANEL or FRAM usage. |

## Build & verify

```sh
mise run check
mise -E h8 run verify-all cat-dvs-upload
```

See [the bench checklist](bench-card.md) before any physical radio test.
