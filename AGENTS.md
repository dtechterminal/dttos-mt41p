# Working on dttos-mt41p

Read `README.md`, `notes/board-facts.md` and `notes/plan.md` first. The
parent's `AGENTS.md` (DTTOS-wrt-main) has the shared rules: single source of
truth, tests, data hygiene, wording. They apply here too.

- **The owner** is whoever the router belongs to. In your own copy that is you.
- This repository holds only what is different on this router. A change that
  suits every router goes into the parent, by pull request.
- `backups/` is each owner's own folder, git ignores it: the router's login, dumps and
  serial numbers. Never commit it, and never quote passwords, serial numbers, MAC or WAN
  addresses, or the fibre identity from it, in git, issues or requests to outside services.
- `backups/router/r '<command>'` runs a command on the router.

## Safety on the router

- Reading is fine. Ask the owner before the first write of any kind to the
  router (flash, U-Boot environment, settings, a new SSH key), before every
  reboot, and before booting our own firmware.
- Take a complete flash backup, and check it, before the first write.
- Never write these: `u-boot` (mtd0, it also holds the ARM trusted firmware),
  `art`, `boarddata`, and the bank that holds the working stock firmware.
- U-Boot cannot be interrupted from the serial port as shipped
  (`bootdelay=-2`). Until that has been changed or another way back is proven,
  a firmware that does not come up has only the bank fallback to save it.
- The laser must never transmit by accident. GPIO 16 is `pon-tx-power`. No
  other router's laser driver may go into an image for this one.
- Do not run unknown tools on the router with `--help`: some start daemons.

## Notes

- `notes/board-facts.md` says for each fact whether it is confirmed or a
  guess. Keep it that way, and add the date.
- Never claim something works before it has worked on the router.
