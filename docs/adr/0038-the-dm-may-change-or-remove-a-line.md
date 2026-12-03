# The DM may change or remove a Line

ADR-0008 made the Combat Log append-only and ADR-0010 built on it: a mistake is answered by a
Correction appended after it, never by an edit, so that "what happened at the table and what
the DM later decided should have happened" stay two readable facts. The Log View was defined
to match: "never a way to change what happened".

That was a decision about who the Logs are for, and it chose wrong. They are the DM's. A DM
who typed a Comment with a typo, clicked the wrong face for a Roll, or hit the goblin meant
for the orc wants the record of their evening to read the way they want to read it back —
not to carry every slip forever beside its repair. An audit trail is a thing nobody at this
table asked for.

So from the Log View the DM may **change** or **remove** a Line, during a fight or outside
one, and the change leaves no trace: a changed Line reads as though it had been written that
way, and a removed one is gone. The files are rewritten to say so.

## What can be changed, and what can only be removed

| Line | Change | Remove |
|---|---|---|
| Comment, combat note | its text | yes |
| Combat value Change (hit points, temporary and maximum hit points, AC, exhaustion, a Condition, concentration) | its new value | yes |
| Roll, in a fight or outside one | its face, Modifier and Difficulty Class | yes |
| Correction | as any Change | yes |
| Pawn moved | no | yes |
| Character changed, Long Rest (outside a fight) | no | yes |
| Combatant joined, Benched, the Order, Initiative | no | no |
| Session and Encounter start and end; Round and Turn headings | no | no |

Movement cannot be changed because the Pawn stands where it stands, and an edited `from` or
`to` would describe a walk that never ended there; removing the record of it is harmless.
The fight's structure is neither: removing a join would leave Turns naming a Combatant the
Log never introduced, and the Session's and Encounter's boundaries are how ADR-0014 and
ADR-0016 find a fight inside an evening.

## In a fight, the state follows

ADR-0008 still holds where it matters most: the Combat Log is the state, and the tracker is a
fold over it. So a change or removal in a Combat Log **re-folds the fight**. Nothing is added
up: the fold sets each value to a Change's *after*, so removing the goblin's 20 → 12 in Round
2 leaves it at 5 if Round 3 set 5, and returns it to 12 only if Round 3's Change is the one
removed. A DM who wants 13 sets 13, which records a new Change now. A Player's numbers, once
re-folded, reach their Character and its other Pawns exactly as any Change's do (ADR-0037).

The open Turn is no different: removing a Change still in its buffer takes it out and
re-folds.

Only a fight still going follows. In a fight the DM has stopped, a change or removal changes
the record and nothing else, as in a Session Log: the evening has moved on since — a Long
Rest, a heal in the street — and re-folding a finished fight and writing its Players' numbers
through would overwrite what happened after it with what happened before.

A **paused** fight — one left running when the DM opened another Map — is in between, and
needs no rule of its own. It is re-folded from its Log when it resumes, so an edit to a
Creature takes effect then. Its Players are brought to their Characters' numbers on resume,
because the Character wins (ADR-0037), so for them the edit changes the record only: by then
the Character holds their real numbers, which may have moved while the fight was paused.
Writing a Player's re-folded numbers through at the moment of the edit was rejected for the
same reason as re-folding a stopped fight.

An edit touches only the Line the DM edited. The fold does no arithmetic, and neither does
the edit: removing the goblin's 20 → 12 leaves Round 3 reading 12 → 5, though the goblin went
into it at 20. Rewriting the *before* of every later Change to agree would change Lines the
DM never touched, without a trace, and a DM who wants Round 3 to read differently changes it.

A Session Log is a record and drives nothing but "is the evening running, and is it
mid-fight", so changing or removing one of its Lines changes the text and nothing else. A
Long Rest removed from the Log was still taken; a Character's numbers are set in the roster.

## The correction cursor stays

ADR-0010's Previous/Next cursor is unchanged and still appends Corrections. It is shipped and
proven at a table, and a Correction is now simply one more Line the DM can change or remove,
so keeping it costs nothing and takes no freedom away. ADR-0010's reasons for appending —
that a rewritten Turn destroys the distinction between what happened and what was wished —
no longer bind the Log View; they still describe why the cursor works the way it does.

## Editing a Session Log during a fight

ADR-0014 silences the Session Log while an Encounter runs so that no event is *recorded*
twice. Changing an earlier Comment records nothing, so it is allowed mid-fight.

## Consequences

The Logs are no longer append-only files. They are still appended to as the evening goes —
that is still how a Line is born and still what makes a crash cost at most one Turn — but an
edit rewrites the file, and must do so atomically so a crash mid-edit leaves either the old
file or the new one.

What happened at the table and what the DM later preferred can no longer be told apart in the
file. That was ADR-0010's whole point and it is given up deliberately.

The Table Record a later reader takes from these files — `dm-realm`'s import among them —
reads whatever the DM left there, which is the point.

## Considered Options

- **Keep append-only; change means appending an amendment, remove means appending a strike**
  — rejected. It keeps every slip on screen and in the file, and the DM asked for a record
  they control, not one that remembers their mistakes for them.
- **A trace on every edited or removed Line** — rejected for the same reason.
- **Rewrite through the correction cursor too, writing no more Corrections** — rejected: it
  changes shipped behaviour for no gain the Log View does not already give.
- **Retire the correction cursor** — rejected: during a fight it is faster than opening the
  Log View, and it already works.
- **Edits outside a fight move a Character's numbers** — rejected: outside a fight the
  Session Log is a record, and the roster is where a Character's numbers are set. One place
  to change them is the rule ADR-0037 bought.
