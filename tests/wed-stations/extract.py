#!/usr/bin/env python3
# extract.py stations <mt76 folder> <mac80211 folder>   for tests/wed-stations
# extract.py types|reset <mt76 folder>                   for tests/wed-driver
# The functions and types named here, as they are in the sources, as one C file. A
# "?" is for one that not every version has. "enum with X" is one without a name.
import re
import sys

STATIONS = [
    ("mt7915/mt7915.h", ["?#define MT7915_WED_V1_WCID_"]),
    ("mt76.h", ["?mt76_wcid_idx_lost"]),
    ("util.c", ["__mt76_wcid_alloc"]),
    ("wed.c", ["?mt76_wed_wcid_flush", "?__mt76_wed_wcid_flush"]),
    ("mac80211.c", [
        "mt76_reset_device", "mt76_sta_teardown", "mt76_sta_replay_drop",
        "mt76_sta_add", "__mt76_sta_remove", "?mt76_sta_remove_lost",
        "mt76_sta_remove", "mt76_sta_state", "mt76_sta_pre_rcu_remove"]),
    ("mt7915/init.c", ["mt7915_global_wcid_init"]),
    # each before the next, which uses it
    ("mt7915/mcu.c", ["mt7915_mcu_set_wtbl_pn"]),
    ("mt7915/mac.c", [
        "?#define MT7915_PN_PER_SEC", "?mt7915_mac_key_pn_in_chip", "?mt7915_mac_reset_key_pn_iter",
        "?mt7915_mac_reset_key_pn", "?mt7915_mac_restore_key_pn"]),
    ("mt7915/main.c", [
        "mt7915_dev_running", "mt7915_stop", "get_free_idx", "get_omac_idx",
        "mt7915_wed_wds_active", "mt7915_wcid_is_wds", "mt7915_wcid_wds_alloc",
        "mt7915_wcid_alloc", "?mt7915_wcid_sta_alloc", "?mt7915_wcid_wed_used",
        "?mt7915_wcid_hold",
        "mt7915_add_interface", "mt7915_remove_interface",
        "?__mt7915_set_key", "mt7915_set_key", "mt7915_bss_rfch_update_iter",
        "mt7915_bss_info_changed", "mt7915_start_ap", "mt7915_stop_ap",
        "mt7915_mac_sta_add", "__mt7915_drop_sta", "mt7915_drop_other_sta",
        "mt7915_mac_sta_event", "mt7915_mac_sta_remove", "mt7915_ampdu_action",
        "mt7915_sta_rc_work", "mt7915_sta_set_airtime_weight",
        "mt7915_sta_set_txpwr",
        "mt7915_net_fill_forward_path", "mt7915_reconfig_complete"]),
    ("mt7915/mac.c", ["mt7915_mac_full_reset", "mt7915_mac_sta_rc_work"]),
    ("mt7915/mcu.c", ["mt7915_mcu_add_beacon"]),
]
MAC80211 = [("util.c", ["ieee80211_reconfig_stations"])]

TYPES = [
    ("mt76.h", [
        "#define MT_QFLAG_", "#define __MT_WED_", "#define MT_WED_", "enum mt76_wed_type",
        "enum mt76_band_id", "enum mt76_txq_id", "enum mt76_mcuq_id",
        "enum mt76_rxq_id", "struct mt76_bus_ops", "struct mt76_queue_regs",
        "struct mt76_queue", "struct mt76_queue_ops",
        "#define __mt76_", "#define mt76_rr", "#define mt76_wr", "#define mt76_rmw",
        "#define mt76_set", "#define mt76_clear", "#define mt76_poll",
        "#define mt76_queue_", "#define mt76_init_queues", "#define mt76_for_each_q_rx",
        "mt76_queue_is_wed_tx_free", "mt76_queue_is_wed_rro",
        "mt76_queue_is_wed_rro_ind", "mt76_queue_is_wed_rro_rxdmad_c",
        "mt76_queue_is_emi", "mt76_queue_is_npu", "mt76_queue_is_npu_tx",
        "mt76_queue_is_npu_rx", "mt76_queue_is_npu_txfree", "#define MT_RX_BUF_SIZE"]),
    ("mt7915/mt7915.h", [
        "enum mt7915_txq_id", "enum mt7915_rxq_id", "enum mt7916_rxq_id",
        "#define MT7915_TX_", "#define MT7915_RX_", "#define MT7915_MAX_QUEUE",
        "#define MT7915_HW_TOKEN_SIZE"]),
    ("mt76.h", ["#define MT76_MCU_CMD_READ"]),
    ("mt76_connac_mcu.h", [
        "#define __MCU_CMD_FIELD_", "#define MCU_CMD(", "#define MCU_EXT_CMD(",
        "#define MCU_WA_", "enum with MCU_CMD_EXT_CID", "enum with MCU_EXT_CMD_RED_ENABLE"]),
    ("mt7915/mcu.h", [
        "#define MT7915_MCU_CMD_", "enum with MCU_WA_PARAM_CMD_SET",
        "enum with MCU_WA_PARAM_RED", "enum with SER_QUERY"]),
]
RESET = [
    ("mt7915/mmio.c", ["mt7916_reg[]", "mt7916_offs[]"]),
    ("mt76.h", ["mt76_init_tx_queue", "mt76_init_mcu_queue"]),
    ("mt76_connac_mac.c", ["mt76_connac_init_tx_queues"]),
    ("mmio.c", [
        "mt76_mmio_rr", "mt76_mmio_wr", "mt76_mmio_rmw", "mt76_mmio_write_copy",
        "mt76_mmio_read_copy", "mt76_set_irq_mask"]),
    ("dma.c", [
        "mt76_dma_read_dma_idx", "mt76_dma_sync_idx", "mt76_dma_queue_reset",
        "mt76_dma_kick_queue", "mt76_dma_tx_cleanup", "mt76_dma_alloc_queue",
        "mt76_dma_rx_reset"]),
    ("wed.c", ["mt76_wed_dma_setup"]),
    ("mt7915/mmio.c", ["mt7915_dual_hif_set_irq_mask"]),
    ("mt7915/mt7915.h", [
        "#define mt7915_wed_reset_step", "mt7915_wed_trial_mark", "mt7915_wed_no_reset",
        "mt7915_chip_is_lost", "mt7915_irq_enable", "mt7915_irq_disable"]),
    ("mt7915/mmio.c", [
        "__mt7915_reg_addr", "mt7915_memcpy_fromio", "mt7915_irq_tasklet",
        "mt7915_irq_handler"]),
    ("mt7915/pci.c", [
        "mt7915_put_hif2", "?mt7915_pci_hif_intx", "mt7915_pci_function_off",
        "mt7915_pci_chip_off"]),
    ("mt7915/init.c", ["mt7915_wfsys_reset", "mt7915_set_hw_init_done"]),
    ("mt7915/dma.c", [
        "mt7915_init_tx_queues", "mt7915_dma_config", "__mt7915_dma_prefetch",
        "mt7915_dma_prefetch", "mt7915_dma_disable", "mt7915_dma_wed_v1_config",
        "mt7915_dma_wed_v1_restore", "mt7915_dma_wed_mode_off",
        "mt7915_dma_start", "mt7915_dma_enable", "mt7915_dma_init",
        "?mt7915_dma_wed_off", "mt7915_dma_reset", "mt7915_dma_cleanup"]),
    ("mt7915/mac.c", [
        "mt7915_mac_restart", "mt7915_mac_full_reset", "mt7915_mac_reset_napi_enable",
        "mt7915_mac_chip_lost", "?mt7915_mac_chip_lost_tell", "mt7915_mac_chip_off",
        "mt7915_mac_chip_lost_work",
        "mt7915_mac_wed_trial",
        "mt7915_mac_full_reset_queue", "mt7915_mac_reset_l1_abort",
        "mt7915_mac_reset_work", "mt7915_reset"]),
    ("mt7915/mcu.c", [
        "mt7915_mcu_cmd_lost", "mt7915_mcu_parse_response", "mt7915_mcu_wa_cmd",
        "mt7915_mcu_set_ser", "mt7915_red_set_watermark", "mt7915_mcu_set_red",
        "mt7915_mcu_restore_red",
        "mt7915_mcu_no_answer", "mt7915_driver_own", "mt7915_firmware_state",
        "mt7915_mcu_init_firmware", "mt7915_mcu_init", "mt7915_mcu_exit"]),
    ("mt7915/init.c", ["mt7915_stop_hardware"]),
    ("mt7915/pci.c", ["?mt7915_pci_hif2_off", "__mt7915_pci_probe", "mt7915_pci_probe"]),
    ("mt7915/main.c", [
        "mt7915_dev_running", "mt7915_start", "mt7915_stop", "mt7915_reconfig_complete"]),
    ("mt7915/debugfs.c", [
        "#define MT7915_WED_TRIAL", "mt7915_wed_trial_set", "mt7915_sys_recovery_get",
        "mt7915_sys_recovery_set"]),
]


def find(source, name):
    """A macro (all that begin so), a type, a table, or a function from its return
    type to its last brace: a list of (position, text)."""
    if name.startswith("#define "):
        at = r"^#define %s(?:[^\\\n]|\\.)*\n" % re.escape(name[8:])
        return [(m.start(), m.group(0)) for m in re.finditer(at, source, re.M | re.S)]
    if name.startswith("enum with "):
        at = r"^enum \{\n[^}]*?\b%s\b[^}]*\};\n" % re.escape(name[10:])
    elif name.startswith(("struct ", "enum ")):
        at = r"^%s \{\n.*?^\}[^;\n]*;\n" % re.escape(name)
    elif name.endswith("[]"):
        at = r"^static const [^\n]*\b%s = \{\n.*?^\};\n" % re.escape(name)
    else:
        at = (r"^(?:(?:static|int|void|bool|struct)[^\n;(#]*\n)?"
              r"(?:[a-z][^\n;#(]*)?\b%s\([^;{]*?\)\n\{\n.*?^\}\n" % re.escape(name))
    found = re.search(at, source, re.M | re.S)
    return [(found.start(), found.group(0))] if found else []


def show(folder, wanted):
    for path, names in wanted:
        source = open(folder + "/" + path).read()
        for name in names:
            found = find(source, name.lstrip("?"))
            if not found and name[0] != "?" and name != "#define mt7915_wed_reset_step":
                sys.exit("%s: no %s" % (path, name))
            if name == "__mt7915_drop_sta":
                print(find(source, "struct drop_sta_iter")[0][1])
            if found and name == "?mt7915_wcid_sta_alloc":
                print("#define HAVE_WED_V1 1")
            for at, text in found:
                if "#define " not in name:
                    print("/* %s, line %d */" % (path, source[:at].count("\n") + 1))
                print(text)


what = sys.argv[1]
if what == "stations":
    show(sys.argv[2], STATIONS)
    show(sys.argv[3], MAC80211)
else:
    show(sys.argv[2], {"types": TYPES, "reset": RESET}[what])
