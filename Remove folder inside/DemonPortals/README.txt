Demon Portals (standalone)
==========================
Extracted from EbonAPI-AutoCallboard (EbonAPI 3.1.7). Install: copy the "DemonPortals"
folder into Interface\AddOns. No EbonAPI needed. Needs the Ebonhold client addon
(ProjectEbonhold) for the portal positions.

What it does
- Listens to the server's portal packets (opcodes 1294-1297) and tracks the open portals.
- Arrow pointing at the closest open Demon Portal (as the crow flies).
- Counter showing how many portals are open on your continent (click to refresh).
- "Drained by the rift" timer (aura 902052) shown under the arrow.
- "Refresh Portals" button under the arrow: re-requests the list and re-picks the closest portal.

Commands (/dportal or /demonportals)
  /dportal            toggle arrow        /dportal count   toggle counter
  /dportal lock|unlock                    /dportal scale 0.5-3
  /dportal refresh    ask server for list /dportal reset   reset positions

Left out on purpose: auto-teleport to checkpoints, travel button, routes, skins.
License: PolyForm Noncommercial 1.0.0 (see LICENSE.txt) - noncommercial use only, keep the notice.
