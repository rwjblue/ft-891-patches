; Test-only simulator bridge for beacon-bus clients (sotamat / wspr-beacon).
; Links the real beacon-bus assembly into a client's isolated test_sim.s harness
; and exports all bb_* public jump-table symbols as globals.
	.include "patches/beacon-bus/entry.s"
	.include "patches/beacon-bus/rf.s"
	.include "patches/beacon-bus/ui_disp.s"

	.global bb_ensure_init, bb_session_claim, bb_session_release
	.global bb_utc_get, bb_utc_set, bb_utc_sync_slot, bb_utc_nudge
	.global bb_lfsr_next, bb_dds2_begin, bb_dds2_apply_delta, bb_dds2_restore
	.global bb_vfo_snapshot, bb_vfo_set, bb_vfo_restore, bb_vfo_restore_ext, bb_vfo_check_drift
	.global bb_check_band_legal, bb_calc_eff_pwr, bb_check_rx_idle, bb_read_swr
	.global bb_tx_start, bb_tx_cancel, bb_tx_status, bb_tx_swr_guard, bb_rx_drained
	.global bb_tune_start, bb_tune_step, bb_tune_info
	.global bb_disp_copy, bb_disp_spaces, bb_disp_open_dlg, bb_disp_fmt2
	.global bb_disp_fmt_hms, bb_disp_fmt_swr, bb_disp_set_sk24, bb_disp_enable_sub
	.global bb_disp_edit_caret, bb_ui_step_wrap, bb_edit_step_char37
	.global bb_edit_io, bb_tone_io, bb_sym_io, bb_freq_io
	.global bb_fram_cksum, bb_parse_2dec, bb_disp_edit_time

	.equ bb_ensure_init, bb_ensure_init_impl
	.equ bb_session_claim, bb_session_claim_impl
	.equ bb_session_release, bb_session_release_impl
	.equ bb_utc_get, bb_utc_get_impl
	.equ bb_utc_set, bb_utc_set_impl
	.equ bb_utc_sync_slot, bb_utc_sync_slot_impl
	.equ bb_utc_nudge, bb_utc_nudge_impl
	.equ bb_lfsr_next, bb_lfsr_next_impl
	.equ bb_dds2_begin, bb_dds2_begin_impl
	.equ bb_dds2_apply_delta, bb_dds2_apply_delta_impl
	.equ bb_dds2_restore, bb_dds2_restore_impl
	.equ bb_vfo_snapshot, bb_vfo_snapshot_impl
	.equ bb_vfo_set, bb_vfo_set_impl
	.equ bb_vfo_restore, bb_vfo_restore_impl
	.equ bb_vfo_restore_ext, bb_vfo_restore_ext_impl
	.equ bb_vfo_check_drift, bb_vfo_check_drift_impl
	.equ bb_check_band_legal, bb_check_band_legal_impl
	.equ bb_calc_eff_pwr, bb_calc_eff_pwr_impl
	.equ bb_check_rx_idle, bb_check_rx_idle_impl
	.equ bb_read_swr, bb_read_swr_impl
	.equ bb_tx_start, bb_tx_start_impl
	.equ bb_tx_cancel, bb_tx_cancel_impl
	.equ bb_tx_status, bb_tx_status_impl
	.equ bb_tx_swr_guard, bb_tx_swr_guard_impl
	.equ bb_rx_drained, bb_rx_drained_impl
	.equ bb_tune_start, bb_tune_start_impl
	.equ bb_tune_step, bb_tune_step_impl
	.equ bb_tune_info, bb_tune_info_impl
	.equ bb_disp_copy, bb_disp_copy_impl
	.equ bb_disp_spaces, bb_disp_spaces_impl
	.equ bb_disp_open_dlg, bb_disp_open_dlg_impl
	.equ bb_disp_fmt2, bb_disp_fmt2_impl
	.equ bb_disp_fmt_hms, bb_disp_fmt_hms_impl
	.equ bb_disp_fmt_swr, bb_disp_fmt_swr_impl
	.equ bb_disp_set_sk24, bb_disp_set_sk24_impl
	.equ bb_disp_enable_sub, bb_disp_enable_sub_impl
	.equ bb_disp_edit_caret, bb_disp_edit_caret_impl
	.equ bb_ui_step_wrap, bb_ui_step_wrap_impl
	.equ bb_edit_step_char37, bb_edit_step_char37_impl
	.equ bb_edit_io, bb_edit_io_impl
	.equ bb_tone_io, bb_tone_io_impl
	.equ bb_sym_io, bb_sym_io_impl
	.equ bb_freq_io, bb_freq_io_impl
	.equ bb_fram_cksum, bb_fram_cksum_impl
	.equ bb_parse_2dec, bb_parse_2dec_impl
	.equ bb_disp_edit_time, bb_disp_edit_time_impl
