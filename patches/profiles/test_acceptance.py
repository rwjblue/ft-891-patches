"""Profile picker actions against MAIN, PANEL, stock FRAM and the DSP queue."""

from binascii import crc_hqx

from tools.acceptance import RadioTestCase

SLOT = 0x5810
PROTECTED = (0, 1, 2, 3, 4, 24, 30, 36, 39, 53, 91, 144)
PANEL_OP_BYTE4 = 0xFF295F
PANEL_OP_BYTE5 = 0xFF2960
PANEL_PWM_CH3_CACHE = 0xFF2D22
PANEL_PWM_TMR1_CACHE = 0xFF2D23
PANEL_PWM_TMR0_CACHE = 0xFF2D24


class ProfilesAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "lifecycle-bus", "function-pages", "profiles")

    def test_grid_wrap_and_back_without_changes(self):
        self.open_profiles()
        before = self.sim.fram_bytes()
        writes = self.sim.status().fram_write_count
        frames = set()
        for cursor in (0, 3, 2, 1):
            grid = self.panel_ram(0xFF2A19, 43)
            self.assertEqual(grid[:3], bytes([cursor, 9, 0]))
            self.assertEqual(grid[3:19], f"PROFILE {cursor + 1}: EMPTY".encode())
            for i, label in enumerate((b"SSB", b"CW", b"FT8", b"USR")):
                cell = grid[19 + i * 6 : 25 + i * 6]
                self.assertEqual(cell[0], len(label) | (0x80 if i == cursor else 0))
                self.assertEqual(cell[1:], label.ljust(5))
            frames.add(self.lcd())
            self.turn_multi(-1)
        self.assertEqual(len(frames), 4)
        self.turn_multi(1)
        self.tap("F")
        self.assertEqual(self.panel_ram(0xFF2A1C, 4), b"MODS")
        self.tap("MULTI")
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 2: EMPTY")
        self.long_hold("F")
        self.assert_on_operating_screen()
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assertEqual(self.sim.status().fram_write_count, writes)

    def test_opening_hold_and_chords_cannot_save(self):
        for _ in range(4):
            self.tap("F")
        before = self.sim.fram_bytes()
        live = self.live()
        self.long_hold("MULTI", hold_ms=1800)
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")
        # Exercise each hold independently of the six-second inactivity timer.
        opened = self.sim.snapshot()
        for key in ("A", "B", "C"):
            self.sim.restore(opened)
            self.long_hold(key)
            self.assertEqual(self.sim.fram_bytes(), before)
            self.assertEqual(self.live(), live)
        self.sim.restore(opened)
        self.chord("MULTI", "QMB")
        self.assert_ram(0xFF9050, b"\x02")
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assertEqual(self.live(), live)
        self.turn_multi(-1)
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P4:USR", board="panel")
        self.assert_fram(SLOT + 3 * 212, b"\xa2")
        self.assert_fram(SLOT, before[SLOT : SLOT + 3 * 212])

    def test_held_open_on_saved_slot_cannot_load_or_overwrite(self):
        self.save()
        self.assertEqual(self.cat("PC037;"), "")
        self.assert_cat("PC;", "PC037;")
        self.tap("F")  # last real page
        self.tap("F")  # MODS
        before = self.sim.fram_bytes()
        live = self.live()
        self.long_hold("MULTI", hold_ms=1800)
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: SAVED")
        self.assertEqual(self.sim.fram_bytes(), before)
        self.assertEqual(self.live(), live)

    def test_old_chord_no_longer_opens_picker(self):
        self.chord("F", "QMB")
        self.assert_ram(0xFF9050, b"\0")
        self.assert_ram(0xFF901A, b"\0")
        self.assertNotIn("P1:SSB", self.sub_line(board="panel") or "")
        observed = self.lcd(), self.sim.fram_bytes()
        self.restore_baseline(self._session.boot_snapshot(self.patches[:-1])[0])
        self.chord("F", "QMB")
        self.assertEqual((self.lcd(), self.sim.fram_bytes()), observed)

    def test_timeout_and_restart_discard_selection(self):
        self.open_profiles()
        before = self.sim.fram_bytes()
        self.turn_multi(1)
        self.advance(6500)
        self.assert_on_operating_screen()
        self.assert_ram(0xFF9050, b"\0")
        self.assertEqual(self.sim.fram_bytes(), before)
        self.open_profiles()
        self.power_cycle()
        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")

    def save(self):
        self.open_profiles()
        self.long_hold("MULTI")
        # MAIN rebuilds its scratch payload while PANEL displays the last frame.
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        slot = self.fram(SLOT, 212)
        self.assertEqual(slot[0], 0xA2)
        self.assertEqual(slot[210:], crc_hqx(slot[:210], 0xFFFF).to_bytes(2, "big"))

    def recall(self):
        self.open_profiles()
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")

    def overwrite(self, offset, data):
        image = bytearray(self.sim.fram_bytes())
        image[SLOT + offset : SLOT + offset + len(data)] = data
        self.sim.load_fram(bytes(image))

    def seed_valid(self, offset, data):
        slot = bytearray(self.fram(SLOT, 212))
        slot[offset : offset + len(data)] = data
        slot[210:] = crc_hqx(slot[:210], 0xFFFF).to_bytes(2, "big")
        self.overwrite(0, slot)

    def test_save_load_persistence_and_protected_menus(self):
        # Back-to-back CAT replies can collide even on the original picker.
        # Pace the reads as well as the writes across mode changes.
        def settings():
            return "".join(self.cat(q) for q in ("MD0;", "PC;", "KS;", "MS;"))

        for command in ("MD02;", "PC037;", "KS025;", "MS3;"):
            self.assertEqual(self.cat(command, wait_ms=150), "", command)
        self.save()
        self.power_cycle()
        for command in ("MD01;", "PC050;", "KS031;", "MS0;"):
            self.assertEqual(self.cat(command, wait_ms=150), "", command)
        self.assertEqual(settings(), "MD01;PC050;KS031;MS0;")
        live = self.ram(0xFF8D66, 200)
        # Make every saved protected byte (and 02-01 contrast high nibble at 38)
        # differ, without changing live calibration.
        saved = bytearray(self.fram(SLOT + 10, 200))
        for i in PROTECTED:
            saved[i] = live[i] ^ 1
        saved[38] = (live[38] ^ 0x10) & 0xF0 | (live[38] & 0x0F)
        self.seed_valid(10, saved)
        before = self.sim.fram_bytes()
        alignment = self.ram(0xFF8BA2, 302)
        self.recall()
        for reboot in (False, True):
            if reboot:
                self.power_cycle()
            with self.subTest(reboot=reboot):
                self.assertEqual(settings(), "MD02;PC037;KS025;MS3;")
                for i in PROTECTED:
                    self.assertEqual(self.ram(0xFF8D66 + i)[0], live[i])
                    self.assertEqual(self.fram(0x01E6 + i)[0], live[i])
                self.assertEqual(self.ram(0xFF8D66 + 38)[0], live[38])
                self.assertEqual(self.fram(0x01E6 + 38)[0], live[38])
                self.assert_ram(0xFF8BA2, alignment)
                self.assert_fram(0, before[:0x138])  # signatures and factory alignment
                after = self.sim.fram_bytes()
                # Only speed, TX meter, HF SSB power and RX band mode differ.
                self.assertEqual(
                    {i for i, (a, b) in enumerate(zip(before, after)) if a != b},
                    {0x198, 0x19F, 0x24C, 0x9AC},
                )

    def live(self):
        return (
            self.ram(0xFF2070),
            self.ram(0xFF8CD3, 2),
            self.ram(0xFF8CE6, 3),
            self.ram(0xFF8D18, 8),
            self.ram(0xFF8D66, 200),
        )

    def test_recheck_slot_after_picker_opens(self):
        self.save()
        self.cat("PC037;KS025;")
        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: SAVED")
        opened = self.sim.snapshot()
        slot = self.fram(SLOT, 212)
        for case, offset in (
            ("commit", 0),
            ("mode", 1),
            ("speed", 7),
            ("power", 10 + 102),
            ("last menu byte", 209),
            ("CRC", 211),
            ("invalid mode with valid CRC", None),
            ("legacy", None),
            ("uncommitted", None),
            ("truncated", None),
        ):
            with self.subTest(case=case):
                self.sim.restore(opened)
                damaged = bytearray(slot)
                if offset is not None:
                    damaged[offset] ^= 1
                elif case == "invalid mode with valid CRC":
                    damaged[1] = 11
                    damaged[210:] = crc_hqx(damaged[:210], 0xFFFF).to_bytes(2, "big")
                elif case == "legacy":
                    damaged[:2] = b"P\x01"
                elif case == "truncated":
                    damaged[120:] = b"\xff" * 92
                else:
                    damaged[0] = 0
                self.overwrite(0, damaged)
                before = self.sim.fram_bytes()
                live = self.live()
                self.tap("MULTI")
                self.assertEqual(self.live(), live)
                self.assertEqual(self.sim.fram_bytes(), before)
                self.assert_sub_line("EMPTY", contains=True, board="panel")

    def test_ptt_edge_during_multi_hold_and_release(self):
        self.save()
        self.cat("PC037;")
        self.open_profiles()
        self.press("MULTI", settle_ms=100)
        pressed = self.sim.snapshot()
        for save, delay in ((False, 30), (True, 925)):
            with self.subTest(save=save):
                self.sim.restore(pressed)
                self.advance(delay)
                self.assert_ram(0xFF9050, b"\x03")  # fresh MULTI still held
                before = self.sim.fram_bytes()
                live = self.live()
                self.sim.set_ptt(mic=True)
                if not save:
                    self.release("MULTI", settle_ms=0)
                self.advance(120)
                self.assertTrue(self.ram(0xFF2011)[0] & 0x80)
                self.assertEqual(self.live(), live)
                self.assertEqual(self.sim.fram_bytes(), before)
                if save:
                    self.release("MULTI")
                self.ptt(False)
                self.assertEqual(self.cat("PC;"), "PC037;")

    def test_memory_one_enters_memory_tune_without_rewriting_channel(self):
        self.cat("MD02;")
        self.save()
        self.cat("MC001;")
        self.assert_ram(0xFF8CD0, b"\x40")
        record = self.fram(0x275C, 90)
        self.assertEqual(record[0] & 15, 0)
        self.recall()
        self.assert_fram(0x275C, record)
        self.assertNotEqual(self.ram(0xFF8CD0)[0], 0x40)
        self.assertEqual(self.cat("MD0;"), "MD02;")

    def test_split_save_and_load_only_rx_mode(self):
        self.cat("MD02;FB007100000;ST1;")
        tx = self.ram(0xFF2124, 90)
        self.assertNotEqual(tx[0] & 15, 1)
        self.save()
        self.assert_fram(SLOT + 1, b"\x01")
        self.cat("MD03;")
        self.recall()
        self.assertEqual(self.cat("MD0;ST;"), "MD02;ST1;")
        self.assert_ram(0xFF2124, tx)

    def test_data_fm_header_round_trip(self):
        self.save()
        # CAT MD doesn't select this mode; seed the stored mode directly.
        self.seed_valid(1, b"\x0a")
        self.recall()
        self.assertEqual(self.ram(0xFF20CA)[0] & 15, 10)
        self.save()
        self.assert_fram(SLOT + 1, b"\x0a")

    def test_invalid_runtime_values_are_bounded(self):
        self.save()
        self.seed_valid(4, b"\xff" * 6)
        self.recall()
        self.assert_ram(0xFF8CE6, bytes([100, 100, 75]))
        self.assert_ram(0xFF8D18, bytes([60]))
        self.assert_ram(0xFF8D1A, bytes([100]))
        self.assertEqual(self.ram(0xFF8D1F)[0] & 15, 4)

    def test_same_mode_load_requeues_dsp_parameters(self):
        self.save()
        self.open_profiles()
        start = len(self.sim.dsp_log(512))
        self.tap("MULTI", settle_ms=500)
        ops = {cmd.op for cmd in self.sim.dsp_log(512)[start:]}
        # Contour is off: expect its disable command, TX passband and NB config.
        self.assertTrue({0x4A, 0x55, 0x71} <= ops, ops)

    def test_day_night_dimmers_switch_live_on_panel_while_contrast_stays_global(self):
        # Day profile in P1: 02-01 contrast=8, 02-02 key=2, 02-03 LCD=12, 02-04 LED=10
        for cmd in ("EX020108;", "EX020202;", "EX020312;", "EX020410;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.save()

        # Night profile in P2 with updated global 02-01 contrast=11, key=1, LCD=3, LED=2
        for cmd in ("EX020111;", "EX020201;", "EX020303;", "EX020402;"):
            self.assertEqual(self.cat(cmd, wait_ms=150), "", cmd)
        self.open_profiles()
        self.turn_multi(1)
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P2:CW", board="panel")

        # Recall Day (P1): 02-02/02-03/02-04 switch live on PANEL; 02-01 stays 11!
        self.open_profiles()
        self.turn_multi(-1)
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")
        for reboot in (False, True):
            if reboot:
                self.power_cycle()
            with self.subTest(profile="day", reboot=reboot):
                self.assert_cat("EX0201;", "EX020111;")
                self.assert_cat("EX0202;", "EX020202;")
                self.assert_cat("EX0203;", "EX020312;")
                self.assert_cat("EX0204;", "EX020410;")
                self.assertEqual(self.panel_ram(PANEL_OP_BYTE4)[0], 0xBC)
                self.assertEqual(self.panel_ram(PANEL_OP_BYTE5)[0], 0xA2)
                self.assertEqual(self.panel_ram(PANEL_PWM_CH3_CACHE)[0], 12)
                self.assertEqual(self.panel_ram(PANEL_PWM_TMR1_CACHE)[0], 2)
                self.assertEqual(self.panel_ram(PANEL_PWM_TMR0_CACHE)[0], 10)

        # Recall Night (P2): 02-02/02-03/02-04 switch back to Night live on PANEL; 02-01 stays 11!
        self.open_profiles()
        self.turn_multi(1)
        self.tap("MULTI")
        self.assert_sub_line("LOADED P2:CW", board="panel")
        self.assert_cat("EX0201;", "EX020111;")
        self.assert_cat("EX0202;", "EX020201;")
        self.assert_cat("EX0203;", "EX020303;")
        self.assert_cat("EX0204;", "EX020402;")
        self.assertEqual(self.panel_ram(PANEL_OP_BYTE4)[0], 0xB3)
        self.assertEqual(self.panel_ram(PANEL_OP_BYTE5)[0], 0x21)
        self.assertEqual(self.panel_ram(PANEL_PWM_CH3_CACHE)[0], 3)
        self.assertEqual(self.panel_ram(PANEL_PWM_TMR1_CACHE)[0], 1)
        self.assertEqual(self.panel_ram(PANEL_PWM_TMR0_CACHE)[0], 2)

    def test_menu_edit_leaves_profiles_working(self):
        self.edit_menu_setting_and_exit()
        self.open_profiles()
        self.assertEqual(self.panel_ram(0xFF2A1C, 16), b"PROFILE 1: EMPTY")
        self.long_hold("MULTI")
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        self.assert_fram(SLOT, b"\xa2")
        self.assert_wdt_healthy()
