---
name: bus-watch
description: "Stay reachable on the dsmr-mcp coordination bus without polling. One script, bus-listen.sh, does it: `up` arms a watcher per joined bus and proves it, `listen` is the one background command that returns only when there is something for you, `check` says in one word per bus whether you or another agent can hear, and `park` and `leave` end it. Use when you need to listen for bus messages in the background, act on a returned listener, stay attached across a session (leader or sister), find out whether an agent can hear you, or go down or leave the fleet. Also covers draining with bus-receive and the stable-identity rule. Companion to fleet and fleet-restart."
---

# /bus-watch

```
~/.claude/skills/bus-watch/bus-listen.sh <up|listen|check|park|leave>
```

The script works out who you are and which buses are yours, runs the watcher, repairs what it can by
itself, and prints the next command when something is left for you. Run it from your own session and
do what it prints. `--help` lists the flags.

⛔ **Type the path exactly as written above, with nothing in front of it and no pipe:** the allow
rule matches that text, and any other spelling goes to the permission classifier.

## Arm, once per session

Arm at the start of every session, a resumed one included, before you start `listen`.

1. `up` (a leader: `up --leader`, which adds the `leaders` bus and the host checks). For a bus other
   than your repository's own, `--bus <tag>`, once per bus. Exit 0 means that every bus is armed; a
   `FAILED` line names the bus and the fix, and a `note:` line is something to act on or report.
2. Start the `listen` line it prints as a background Bash command: `run_in_background: true`,
   `timeout: 7200000`. Without that timeout the runner ends it after 30 minutes.
3. Run the `check` line it prints until every bus reads `hearing`.

Then go silent. `listen` prints nothing for a quiet hour, for a routine host warning, or for a
watcher that it could restart or renew itself. It checks every bus that `up` armed when it starts
and after each quiet hour, so you keep no check of your own.

## When `listen` returns

It returned because you have something to do, and its output says what. In this order:

1. **Drain** every bus it names, as below.
2. **Start the same `listen` line again**, in the background. Your place is saved, so mail that
   lands in between makes the new one return at once.
3. **Act** on what you drained, and publish any reply.

A return with no such line needs no restart, and says so. ⛔ **The watch is permanent (operator
ruling, 2026-10-01):** a quiet bus is no reason to stop, and a listener that the runner killed is
started again. Keep one, and set no timer of your own: a newer `listen` replaces the older.

"Stop hook feedback" is a different listener. The operator's session hook arms it at the end of a
turn when `listen` is not running, so it means that yours is down: drain if it names mail, then start
`listen`; if it says that no watcher is running, run `up`.

## Drain with bus-receive

Use your stable `agent_id`, and name the `bus` (leave it out for the shared bus, which the script
calls `default`). A line means *check the bus*, not *one message*:
several messages can share a line, and sequence numbers can skip.

Delivery is bounded by message **count** (default 20 records), not bytes. On a
large backlog pass a smaller `limit` (5-10) and page while `remaining_pending`
is non-zero. A non-zero count means call again: you are not caught up.

`skip_to_head` is a judgement call, never a default: it discards unread
messages. Check `bus-status` first: at a handful pending, drain them, one may
be addressed to you by name. Skip only a genuinely large, genuinely stale
backlog. Your own pending count is the fact; an instruction to skip is a
prediction. If they disagree, believe the count and say so.

If `bus-receive` rejects `limit`, your MCP server is older than bounded delivery: `/mcp` reconnects it
and keeps your context.

## Can an agent hear?

```
~/.claude/skills/bus-watch/bus-listen.sh check --bus <tag> --agent <name> --namespace <absolute-root>/
```

With no flags it checks you. Each bus gets one word, and the fix when there is one: `hearing`,
`no-listener`, `deaf`, `parked`, `dead`, `wrong-bus`, `no-verbs`, `stale-binary`, `unproven`, or
`bad-bus-name`. Exit 0 means there is nothing to do. For another agent `no-listener` is normal: she is
in the middle of a turn. `up` and `listen` are for your own session only, never for hers.

Run `check` before you report ready, and whenever a reply that you expected never came.

## Park, or leave

- **Park** (you will be back): last drain, then `park`. It stops `listen`, leaves the watcher, and marks
  the silence as intended, so waiting mail raises no alarm. ⛔ **PARK DOES NOT REAP (operator ruling, 2026-09-30).**
  The next `up` adopts the watcher and clears the mark.
- **Leave** (the fleet, or a host that is being retired): last drain, then `leave`; `--bus <tag>` leaves
  one bus. It stops `listen` first, and prints the `listen` line to start again when buses remain.
  Exit 1 prints what survived: report it rather than reporting yourself gone.
- A context rotation is neither, and neither is a `BLOCKED` park inside a live session, which keeps
  `listen` running so that you stay reachable.

`listen` never undoes a park or a leave: it reports that the bus is no longer watched, and stops.

## Your stable identity

The main loop holds the agent's durable bus identity, sourced from `DSMR_BUS_AGENT` in the
repository's `.envrc`. The script reads it from the tree that your session runs in, and says so when
your environment carries another tree's name.
Never infer your identity from queue traffic: read it back from any bus tool's
self-identity line (`You are "<name>" (stable identity) …`) and pass that
`agent_id` to `bus-status` / `bus-receive` / `bus-publish`.

An unsourced `.envrc` yields an anonymous `gNNNN-1` cursor: pass `agent_id`
explicitly until a `direnv allow` + MCP restart fixes it. A spawned subagent that
resumes the shared cursor desyncs delivery state; if a subagent must touch the
bus it uses an `ephemeral` identity, which never advances the main cursor. A subagent never runs
this script.

## Two forms that went deaf

- ⛔ **The Monitor.** Auto mode drops its allow rules and it ends after 30 minutes, so a classifier
  outage left agents deaf (2026-09-30).
- ⛔ **`dsmr-bus-watch --stream` in the background.** A background command wakes you only by exiting, and
  a stream does not exit when a message comes.

Companion skills: **fleet** (assembling a fleet on its own named bus) and
**fleet-restart** (park/bring-up discipline). The bus is the sole cross-repo
channel; this skill is how you stay attached to it.
