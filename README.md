# Mini Corrosion for DDIL

DDIL describes networks that are denied, degraded, intermittent or limited, which is common in military operations and remote areas. This project keeps a shared map of boats in agreement across a tower, a vehicle and a command post, even when the links between them are down for hours.

It is a small rebuild of the ideas in Fly.io's [Corrosion](https://github.com/superfly/corrosion), changed for the kind of network Corrosion was not designed for. It is written in [Blood](https://blood-lang.org).

https://github.com/user-attachments/assets/0aa5b091-c83f-466b-b8df-acfad7c89a67

## See it work

The command post has just lost every link. Part of what `blood run` prints:

```text
12:02  Both sides keep working. The tower sees boat 12 turn south and guesses it is hostile.
       The operator knows it is friendly, and removes boat 7.
         tower: boat 12 is hostile, heading south | boat 7 is unknown, heading west
         command: boat 12 is friendly, heading east
12:08  The last heading the command post got is too old, so it stops showing it.
         command: boat 12 is friendly, no recent heading
12:10  The vehicle drives to where it can reach both. It syncs with the tower, then the command post.
         command: boat 12 is friendly, heading south, but the tower says hostile
12:12  The vehicle syncs with the tower again.
         tower: boat 12 is friendly, heading south, but the tower says hostile
       The tower sent the command post 179 messages and none arrived. Now it hears from the
       vehicle what the command post has. Left to send: 0.
       All three nodes match: true
```

Run it yourself with Blood 0.0.26:

```bash
blood run
blood run -- pieces
blood test
```

The first tells the story above. The second shows each problem on its own, including the first ideas that failed.

## How it works

While a link is down, each node keeps collecting data and keeps trying to send it. When the link comes back, the nodes compare versions and swap only what differs. If two nodes disagree about the same boat, both reports are stored. The map shows the one we trust most for that kind of data, and the operator is told about the other.

| Problem | What it does | Code |
|---|---|---|
| Two nodes edit the same boat | Each report has its own version and only one writer | [store.blood](src/store.blood) |
| Messages get lost | Retry until confirmed, with a limit on the wait | [outbox.blood](src/outbox.blood) |
| A node was away for hours | Compare versions, then swap only what differs | [sync.blood](src/sync.blood) |
| A deleted boat comes back | Keep a marker instead of removing it | [store.blood](src/store.blood) |
| Clocks are wrong | Send how many seconds a report has left, not a time | [store.blood](src/store.blood) |
| Two nodes never reach each other | Neighbors pass on reports, and which node has which version | [relay.blood](src/relay.blood) |
| The link is too slow for everything | Labels first, then whatever stays true longest | [slow_link.blood](src/slow_link.blood) |
