# tod v1.0.0

Respawn timers for placeholders, notorious monsters and tracked mobs.

## Install

Drop the folder into `Game/addons/` and type `/addon load tod`.

## Use

`/tod` opens the config window.

![tod config](config.png)

## Notes

- Arrive in a zone and its camps arm themselves. Kill a placeholder or a notorious monster and a timer starts.
- The list on screen is sorted by whatever needs you first, and timers survive zoning, relogging and reloading.
- Placeholders you are tracking get their own nameplate color while nobody has claimed them, so the ones that matter stand out from the lookalikes. Pick a bright color from the swatches on the Settings tab. The game only draws names in its own table of muted colors, so while loaded the addon writes the two colors into two rarely used slots of that table and puts them back on unload.
- Settings has an era picker that hides camps added after the expansion you choose, so an era server's list only holds monsters that exist there.
- A mob that comes back late or early gets offered a corrected timer, and anything missing can be added by ID or by targeting it.
- The Farming Mobs tab tracks ordinary mobs for farming. Every mob ID gets its own timer, so ten Goblin Thugs are ten clocks, grouped under one name with one respawn time. Add your target, an ID, or every loaded mob with a name in one press. Farmed IDs can wear a nameplate color of their own, set on the Settings tab. Untick a mob while someone else is killing it and its kills start nothing until you tick it again. Give a mob a note and it shows beside that mob in the window and on its timer.
- Mob IDs are the last three digits of the mob's server ID, so they line up with other addons that show short IDs.

## Credits

Inspired by [Aesk's CampBuddy](https://github.com/JamesAnBo/CampBuddy).

More addons @ https://github.com/AddonsXI
