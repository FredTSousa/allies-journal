# Allies Journal

A World of Warcraft addon that works like a private journal of the players you group with. Write a note on someone you enjoyed playing with (or didn't), keep a record of the times you played together, and see it again when you meet them. Everything stays on your own computer.

I used to add players I liked as friends, and ended up with a huge list of names I couldn't place. This pins them in Blizzard's Recent Allies list with your note instead.

> **Found a problem?** Please [open an issue](https://github.com/FredTSousa/allies-journal/issues) with what you were doing and any error text (BugSack or `/console scriptErrors 1` helps).

## What it does

- **Notes.** When a run ends or someone leaves your group, a small window lets you write a note on them: how they were to play with (Great to play with, Fine, Not for me) and how they played (Strong, Solid, Struggled), quick tags, and the fights, DPS chart and chat from your time together. If two questions feel like too much, there is an option to ask just one ("How was it?").
- **Recent Allies.** Players with a note are pinned in Blizzard's Recent Allies list with a short note, and the interactions Blizzard recorded (fought together, traded and so on) show in their detail. Players you marked Not for me or Struggled aren't pinned unless you turn that on.
- **Session history.** Every run you played together is recorded: when, where, how long, and how it went. Dungeons are tracked one run at a time.
- **Group Finder.** Listings with someone from your journal get a badge and a tooltip with your note, and each listing shows where its leader currently is.
- **Frames and tooltips.** A badge on target, party and raid frames and on nameplates, a line in the tooltip, and a mark next to their name in chat.
- **Your journal (`/aj`).** Everyone you've written about or grouped with, with class, role, online status and your notes. Search it and filter by role, how it went, or whether they're in Recent Allies.
- **Reminders.** A line in chat when someone you have a note on joins your group, and when someone you noted as Great comes online. Both can be turned off.
- **Short groupings.** The note window only opens after you've been grouped for a while (10 minutes by default, set in the options). After a shorter grouping you get a line in chat with how long you were together and a reminder that you can right-click their name to add a note. Raids don't open the note window for everyone: when a raid is over you're asked once whether you want to write notes, and pick who. Raids still show on the Runs list (`/aj runs`) like any other run.

## Commands

| Command | |
| --- | --- |
| `/aj` | Open your journal |
| `/aj options` | Open the settings |
| `/aj queue [unit]` | Write a note on a unit (default: your target) |
| `/aj queuename <name>` | Write a note on someone by name |
| `/aj minimap` | Show or hide the minimap button |
| `/aj help` | Full list |

`/alliesjournal` and `/journal` work too.

## Your data

Everything is stored locally in your own SavedVariables file: your notes, the sessions, and the chat lines captured while grouped with someone you write about. Nothing is uploaded or shared, and nobody else can see it. If you'd rather not keep damage and healing numbers, or chat, each has its own switch in `/aj options` under Recording, with a button to delete what is already saved.

## Installing

Allies Journal is built for the Forever client and only loads there. Copy the `AlliesJournal` folder into that client's `Interface/AddOns/` folder.

## Releasing

Pushing a version tag runs `.github/workflows/release.yml`, which builds the package with BigWigs Packager and uploads it to CurseForge and GitHub. A tag like `v1.0.0` is published as a full release, and a tag containing "beta" (for example `v1.1.0-beta`) is published as a beta. To also publish to WoWInterface or Wago, fill in the `X-WoWI-ID` or `X-Wago-ID` line in `AlliesJournal/AlliesJournal.toc` and add the `WOWI_API_TOKEN` or `WAGO_API_TOKEN` secret to the repository.
