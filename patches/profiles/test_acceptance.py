"""Profile picker actions against MAIN, PANEL, stock FRAM and the DSP queue."""

from tools.acceptance import RadioTestCase

SLOT = 0x5810
PROTECTED = (0, 1, 2, 3, 4, 24, 30, 36, 37, 38, 39, 53, 91, 144)


class ProfilesAcceptanceTests(RadioTestCase):
    patches = ("key-bus", "profiles")

    def save(self):
        self.chord("F", "QMB")
        self.long_hold("MULTI")
        # MAIN rebuilds its scratch payload while PANEL displays the last frame.
        self.assert_sub_line("SAVED  P1:SSB", board="panel")
        self.assert_fram(SLOT, b"P\x01")

    def recall(self):
        self.chord("F", "QMB")
        self.tap("MULTI")
        self.assert_sub_line("LOADED P1:SSB", board="panel")

    def overwrite(self, offset, data):
        image = bytearray(self.sim.fram_bytes())
        image[SLOT + offset : SLOT + offset + len(data)] = data
        self.sim.load_fram(bytes(image))

    def test_save_load_persistence_and_protected_menus(self):
        self.cat("MD02;PC037;KS025;MS3;")
        self.save()
        self.power_cycle()
        self.cat("MD01;")
        self.cat("PC050;KS031;MS0;")
        self.assertEqual(self.cat("MD0;PC;KS;MS;"), "MD01;PC050;KS031;MS0;")
        live = self.ram(0xFF8D66, 200)
        # Make every saved protected byte differ, without changing live calibration.
        saved = bytearray(self.fram(SLOT + 12, 200))
        for i in PROTECTED:
            saved[i] = live[i] ^ 1
        self.overwrite(12, saved)
        self.recall()
        for i in PROTECTED:
            self.assertEqual(self.ram(0xFF8D66 + i)[0], live[i])
            self.assertEqual(self.fram(0x01E6 + i)[0], live[i])
        self.assertEqual(self.cat("MD0;PC;KS;MS;"), "MD02;PC037;KS025;MS3;")
        self.power_cycle()
        self.assertEqual(self.cat("MD0;PC;KS;MS;"), "MD02;PC037;KS025;MS3;")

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
        self.assert_fram(SLOT + 2, b"\x01")
        self.cat("MD03;")
        self.recall()
        self.assertEqual(self.cat("MD0;ST;"), "MD02;ST1;")
        self.assert_ram(0xFF2124, tx)

    def test_data_fm_header_round_trip(self):
        self.save()
        # CAT MD doesn't select this mode; seed the stored mode directly.
        self.overwrite(2, b"\x0a")
        self.recall()
        self.assertEqual(self.ram(0xFF20CA)[0] & 15, 10)
        self.save()
        self.assert_fram(SLOT + 2, b"\x0a")

    def test_invalid_runtime_values_are_bounded(self):
        self.save()
        self.overwrite(5, b"\xff" * 6)
        self.recall()
        self.assert_ram(0xFF8CE6, bytes([100, 100, 75]))
        self.assert_ram(0xFF8D18, bytes([60]))
        self.assert_ram(0xFF8D1A, bytes([100]))
        self.assertEqual(self.ram(0xFF8D1F)[0] & 15, 4)

    def test_same_mode_load_requeues_dsp_parameters(self):
        self.save()
        self.chord("F", "QMB")
        start = len(self.sim.dsp_log(512))
        self.tap("MULTI", settle_ms=500)
        ops = {cmd.op for cmd in self.sim.dsp_log(512)[start:]}
        # Contour is off: expect its disable command, TX passband and NB config.
        self.assertTrue({0x4A, 0x55, 0x71} <= ops, ops)
