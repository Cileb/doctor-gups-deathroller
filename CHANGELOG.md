## 1.7.0

Free For All, built for players who don't have the add-on:

- **Raid warnings.** As raid leader or assistant, the start, the call for rolls, ties and the result go out as raid warnings, in big text in the middle of everyone's screen.
- **Full results everyone can read:** "Results: Zed 120, Doctor 90, Pip 64, Amy 10. Amy pays Zed 110g. Trade it over!" With lots of players it shows the top three, "+N more" and the lowest.
- **The call for rolls says who's in** ("Rolling time! 5 in: Doctor, Zed, Amy, Pip and Kel. /roll 150 now."), so everyone knows their 1 counted.
- **Nudge button.** While rolling, one click reminds whoever hasn't rolled: "Still waiting on Kel and Pip: /roll 150!". If someone rolled the wrong range, it says that one doesn't count. The window also flags wrong-range rolls.
- **Fewer key presses.** In a group, the emote is skipped unless someone joined from /say or /yell, since they may not be in the group.
- **New key binding: "Post next announcement"** (Options > Keybindings > AddOns > Doctor Gup's Deathroller). It posts the next waiting message from anywhere, even when the Enter box isn't focused. Once bound, the Enter box shows your key.

## 1.6.0

- **Free For All in raid and party chat.** When you're in a group, a Free For All is also announced in raid (or party) chat. It opens with a bit of flavor ("Gold on the table!"), then gives the range, the rule (lowest pays the highest the difference), how to join ("Type 1 to join, -1 to leave") and how long players have. Raid chat also gets the call for rolls, tie re-rolls and the result. Group members see your rolls from anywhere and can type 1 in raid chat to join, so the whole raid can play, not just people standing nearby. Turn it off under Options > Announcements > "Free For All in raid/party chat".
- **Clearer Free For All emote:** "starts a Free For All deathroll, 1-150! Type 1 to join. Lowest roll pays the highest the difference."
- Forever allows one message per key press, so when there are two (the emote and the raid post), the Enter box shows "1 of 2" and each Enter posts one.
- "Let others watch your games" moved to the Interface column in Options.

## 1.5.1

- **Clearer "Press Enter to post" box.** The window behind it now dims, so the box stands out. The box itself is bigger, with a brighter brass edge and a soft shadow, and the question ("Announce to people nearby?") sits in a header. The message is shown in its real chat colour (emote orange, party blue, guild green), so you can see exactly what will appear. ENTER is a bold gold key with a glow, and the countdown line is thicker. It sits over whichever window it belongs to, including the Free For All window.

## 1.5.0

- **Watch games live: 1v1s and Free For Alls.** Target a player and type `/dr watch` (or `/dr watch First Last`), or open the stats window's new **Live** tab to see games in your guild and group, and click one to watch. You can watch from anywhere in the world.
  - **1v1:** a read-only game window with both players, the pot, the odds bar, close calls, the roll ladder and the same dice reveal. Rolls stay out of your chat until the dice land, so nothing is spoiled. If you join partway through, you catch up on the game so far.
  - **Free For All:** a read-only window showing players joining, rolls coming in, ties and who owes whom.
  - Watching is silent, nothing is recorded for spectators, and closing the window stops watching. Up to 10 spectators per game.
  - **Players see who's watching** ("2 watching" in the window title, with names on mouseover). Turn off **Let others watch your games** in Options to keep your games private. That also keeps them off the Live list.
- **New game mode: Free For All.** Type `/dr ffa` (or click **Free For All** in the stats window), pick how high everyone rolls (for example 150), and start.
  - Your character emotes the game, and anyone nearby **types 1 in chat to join** (-1 to leave). Nobody else needs the add-on.
  - When you click **Start rolling** (or after 60 seconds), your character calls everyone in by name to `/roll 150`. Each player's first roll counts.
  - When everyone has rolled (or after 60 seconds, or when you click **Close rolls**), **the lowest roller pays the highest roller the difference**. For example, 120 and 10 means 110g.
  - **Ties** for highest or lowest: just the tied players roll again to decide who wins or pays. The amount still uses the original rolls. If everyone rolls the same, nobody owes anything.
  - The window lists everyone and their rolls as they come in, then shows who owes whom.
  - **It counts for everyone with the add-on, not just the host.** Their add-on tells them when they're in and when to roll. Whoever wins or pays gets the game in their stats, history (marked "free for all") and debts, and debts match on both sides. A result that doesn't match the roll you made isn't recorded.

## 1.4.2

- **The "Press Enter to post" box is now centred over the game window,** wherever you've moved it, instead of the middle of the screen. It still sits in front of everything.

## 1.4.1

- **No more "Press Enter" prompt for challenge announcements.** You already turn these on or off in Options ("Announce challenges"), so challenge, accept, double-or-nothing and call-off emotes no longer ask. After a click, they go out on your next key press outside a text box, such as moving. They never take Enter, so they can't get in the way of typing /roll 100.
- **The "Press Enter to post" box now appears in the centre of the screen,** in front of everything. It's still used for result announcements and open challenges.

## 1.4.0

- **Announce results to Emote, Party or Guild.** The result screen's Announce button now has an arrow that opens a short menu: **Emote** (people nearby), **Party** or **Guild**. Your pick is remembered, and the button shows where it goes ("Announce: Party"). Party and guild messages are in your own voice ("Won a deathroll against Meudayr Darkpaw for 25g in 6 rolls!"), and milestones come along too. In a raid, Party goes to raid chat. Channels you can't use right now are greyed out with the reason. The default is also under Options > Announcements > "Results go to".
- Challenge, accept and open-challenge announcements stay as emotes, since they're for people nearby. A forfeit against someone without the add-on is always an emote, so they see it.

## 1.3.2

- **The "Press Enter to post" bar is now part of the game window.** It slides out under the window like a drawer, and moves, scales and closes with it. If you close the window while an announcement is waiting, the bar stays where the window was. Enter posts, Esc skips (a second Esc closes the window), and the x dismisses it with the mouse.
- **Removed the "Put in" button from the trade banner.** WoW doesn't let add-ons fill in the trade's gold, so the button didn't do anything. The banner now tells you how much to put in the trade's gold box, and still tracks the gold live and settles the debt when the trade completes.

## 1.3.1

- **Fix: announcements work again on WoW Forever.** Since Forever 1.60.1, add-ons can only post emotes after a key press, and a click on an add-on window doesn't count. Announcements now go out at once when you type a `/dr` command or press Enter in the wager window. After a click, a small bar shows what will be posted: press **Enter** to post it or **Esc** to skip it. Every other key keeps working as normal. Unposted announcements are dropped after 30 seconds, so nothing posts late.

## 1.3.0

- **Open challenges: play anyone, add-on or not.** Type `/dr open [gold]` (or click **Open challenge** in the stats window). Your character emotes the challenge, and the first player nearby to type `/roll 100` within 60 seconds is your opponent. That roll is their first roll. The add-on referees the whole game from chat, with the same window, dice reveal, odds and close calls.
- **Challenge in chat.** If the player you target doesn't answer the version check, the button now says **Challenge in chat**: they accept by typing `/roll 100`. Rematches and double or nothing against them work the same way.
- **Chat games, the details:** there's no coin flip (they can't take part in one), and the wager is on trust. Stats, history (marked "no add-on") and debts are kept on your side. Forfeits are announced so they know. If they stop rolling for 2 minutes, you can end the game with no result.
- **Fix: no more ADDON_ACTION_BLOCKED errors from announcements.** Some clients and areas don't let add-ons post emotes. The add-on now checks first and skips them there. If WoW blocks one anyway, it tells you once and stops trying until /reload, instead of raising an error every time. Games are never affected.
- **Odds bar fix:** the bar now uses whoever actually rolled first (it assumed the challenger).

## 1.2.0

- **Coin flip for who rolls first.** The challenger no longer always starts: a coin flip picks who rolls first, and both players are told the result. If the challenger is still on 1.1.x, the challenger rolls first as before.
- **Long names fit.** Names in the player cards, the wager window and the challenge popup shrink to fit their space. If a name is still too long at the smallest size, only the first name is shown.
- **Simpler close-call label.** At 10 or less the label now just reads "CLOSE CALL · ROLL 1 TO"; the chance-of-a-1 hint only shows above 10, where it adds something.
