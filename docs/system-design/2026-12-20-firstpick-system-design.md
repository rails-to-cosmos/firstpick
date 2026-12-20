# Opening a prompt while candidates load

You have just chosen “Release checklist” from a Magit status buffer and
“Meeting notes” from Org. Open the same picker in Magit again. With a
two-item cache, Firstpick offers “Release checklist” first and “Meeting notes”
second. Type “Travel” while the provider is running. When “Travel plans”
arrives, press `TAB` to complete the current input against the expanded list.

## From the caller to the minibuffer

The caller of [firstpick-read](../../firstpick.el) supplies a source,
generation, provider and optional starting list. The source separates
collections. A graph picker could use a graph identifier, command and filter
together. The generation represents the validity of all labels in that
collection. A rename, deletion or change in eligibility requires a new
generation. The caller owns that decision.

Firstpick records the originating major mode before opening the minibuffer.
A caller can override the context, for example to group several Magit modes.
The most recent selections from that context come first. Remaining choices
from the same source follow in recency order. Caller-provided labels fill the
remaining slots. The default limit is 100. A zero limit disables remembered
choices and offers the supplied initial list directly.

The prompt uses an Emacs completion table. It supplies the current strings to
the user's completion style and requests that frontends preserve their order.
The user can accept an exact choice before the collection finishes loading.

## Delivery and cancellation

When the minibuffer becomes idle, Firstpick calls the provider in the origin
buffer. The provider starts work and calls its delivery function once with a
list of strings. Firstpick keeps the existing order, appends the remaining
initial strings and provider results, removes duplicates, and invalidates
the Emacs completion cache. It then runs `firstpick-after-update-hook` in
the owning minibuffer. A listener can request a refresh. Without a listener,
the next completion request reads the expanded table. The frontend controls
display order and highlighting.

If the user quits, the prompt stops accepting deliveries and calls the
provider's cancellation function when supplied for pending work. A late
delivery cannot update a later prompt. A changed generation replaces the
source state. Selection from the obsolete prompt is refused. A provider
startup error before delivery leaves the initial choices available and
reports the error in Emacs. If the provider saved its callback before
failing, a later reply through that callback has no effect. A result
already delivered remains available.

Only accepted choices enter Firstpick's in-memory history. Each source retains
up to the configured number of context and label pairs. Repeating the same
choice in a context moves it to the front. History uses recency, with no
frequency counter or disk storage. Emacs maintains its own minibuffer history.

## When a request ends

Suppose you type `Tr`, then `Trav`. Firstpick disconnects the old callback
before asking the provider to cancel the search for `Tr`. If the worker
retains that callback, it cannot publish or keep the results for `Trav`
alive. Delivery also disconnects the callback before listeners run.

The idle timer and the provider callback share one reference to the
session and its request. Firstpick clears both fields on delivery,
replacement or exit. Emacs can retain recently fired timers for debugging
without keeping the closed prompt and its candidates alive.

A completed request releases its cancellation function. This also applies
when a provider delivers synchronously and returns the function afterward.
A request replaced during startup still needs cancellation if it has yet
to deliver.

An error or quit from a cancellation function or update listener cannot
stop the next query. A failing listener skips the rest of the hook for
that update. Pressing `C-g` exits the prompt and releases its
source even if cancellation fails. Open the picker again and the previous
choices are intact. The prompt receives copies of remembered strings so
a frontend editing a displayed label cannot rewrite history.

## Verification

Try the [timer example](../guide.org) and run the [ERT cases](../../test/test-firstpick.el)
with [make check](../../Makefile). The [roadmap](../roadmap.org) describes
experiments with larger collections.

### Performance checks

On a push or pull request, [CI](../../.github/workflows/check.yml) runs
source tests, then compiles a private copy and runs the same contracts on
bytecode. A first-page scan beyond 100 entries fails the bounded-work test.
The remembered-page workload puts 50 recent choices from a different
context ahead of 50 from the current one in history. The displayed page
must put the current context first and keep the order within each group.
A duplicate-heavy delivery exercises the cost of merging results in order.

The [benchmark](../../test/bench-firstpick.el) then checks each result
against its fixture and emits JSON. Fixture construction and verification
run outside the timed operations. The [development guide](../guide.org)
explains how to apply the same driver to an earlier revision. A failing
contract stops the job. Raw timings support review across matched runs.

### From the first keystroke to selection

Run `make bench-interaction` to open a disposable terminal Emacs. The
[driver](../../test/bench-interaction.py) sends `C-c j`. The first page
contains 100 item labels. The driver types `Z` before the provider releases its reply. The [probe](../../test/bench-interaction.el) registers Icomplete's
refresh callback in that minibuffer. On delivery the text stays in place,
the matching `Zebra-original` becomes selectable, and the driver accepts it.

On the next invocation the same choice leads the first page. The driver
then sends `C-c e` to replace it with `Zebra-edited` and increment the
generation. The old label disappears. The new choice arrives through the
provider. The probe compares eligible IDs with the eager collection and
checks the expected order separately. The [ERT cases](../../test/test-firstpick.el)
also invalidate a prompt while it is open and deliver a reply after quitting.

The Emacs page mark follows forced redisplay. The terminal acknowledgment
also includes a snapshot of the first 100 labels. Emacs counters are
cumulative from command entry. Subtract the delivery-start
mark from delivery for merge and refresh cost. The driver controls when
delivery starts. Terminal round trips include scheduling and communication.
The benchmark measures terminal redisplay. It excludes physical screen
latency, provider I/O and Emacs startup.

### Checking the ranking policy

The [replay](../../test/bench-ranking.el) scores each prompt before recording
the accepted choice. Both policies start from the same recent context and
label pairs. The experimental policy orders the current context's retained
labels by frequency, using recency to break ties. Other contexts still
supply fallback candidates. Reordering this fixed set can change the first
suggestion and navigation cost while leaving page membership unchanged.

## Searching the whole source before expansion

With `:query t`, the provider receives the current text and a callback for
that request. The first page remains available. When the user types `Z`,
the caller searches the entire source. Delivering `Zebra-original` adds it
to the table even when its source position is 100,000. The completion style
filters the resulting table. A frontend that tracks a highlight must restore
it by label when the input still matches. The [Icomplete test](../../test/test-firstpick.el)
selects `bravo`, adds `charlie`, then verifies that pressing return still
accepts `bravo`. The selection listener belongs to the test.

Accepting `Zebra-original` can replace `Z` in two edits. Firstpick keeps
the previous set of labels through that command so it can recognize the
exact choice while the visible list resets to the first page. It drops the
old set at the end of the command. The completion table only needs the
visible candidates and the pending choice. Keeping the table after exit
does not keep the provider alive.

If the text changes to `Ze` and back to `Z`, only the latest request may
publish. Checking the text alone would allow the first reply to overwrite
the last one. The caller can cancel work when a request becomes obsolete.
Firstpick rejects a stale reply even if the worker has already finished.

The [interaction benchmark](../../test/bench-interaction.py) accepts
`--query`. It waits for the query request, then measures prefix search,
delivery and Icomplete refresh together. The complete-source run and query
run must agree on first-page order, matching IDs and the accepted choice.
They intentionally publish different numbers of labels.

Across three warm prompts with 100,000 synthetic labels, the first page
took about 1.1 ms on Emacs 31.2 and 4.4 ms on 29.2 in both modes. The
single-match query reduced the median delay from command entry through
refresh from 90.5 to 2.6 ms and from 860 to 15.6 ms respectively. Provider release through refresh alone took 88.9 versus 1.0 ms on 31.2
and 854.5 versus 10.0 ms on 29.2. After timing, the query probe copies up
to 101 published labels for verification.
Repeated prefixes cause many more hash collisions on 29.2 in this fixture.
The figures describe this label distribution and query selectivity.

## Searching a persistent WebAssembly index

When you run `make bench-wasm`, the [driver](../../test/bench-wasm.el)
gives both providers the same synthetic labels. The Lisp provider searches
with `all-completions`. The [module](../../test/bench-wasm.wat) stores each
ASCII label in 16 bytes and scans rows in source order. It retains this
index between queries. For a broad prefix, the module may find every row.
Each call transfers up to 24 one-based IDs. Emacs looks up the corresponding
strings before the timer stops. The driver checks their order against Lisp.

Replacing 16 adjacent labels exercises the update path. An edited label
must appear under its new prefix. These checks cover fixed-width prefix
search. Unicode matching and worker scheduling require separate measurements.

With 5,482 labels and six alternating trials, the byte-compiled driver
measured these median times in milliseconds with wasm-runtime at
[8c0d1a7](https://github.com/rails-to-cosmos/wasm-runtime/commit/8c0d1a7221f5be09466bec8024df6277ca492120).

| Operation | Lisp 31.2 | WASM 31.2 | Lisp 29.2 | WASM 29.2 |
|---|---:|---:|---:|---:|
| Build | 0.016 | 0.647 | 0.086 | 2.063 |
| All rows | 0.103 | 1.392 | 1.025 | 3.197 |
| 100 hits | 0.093 | 0.117 | 1.091 | 0.180 |
| Replace 16 | 0.013 | 0.022 | 0.056 | 0.047 |

The first module load added 20.8 ms on 31.2 and 9.3 ms on 29.2.
Selective queries on 29.2 can recover that cost over repeated use.
Broad results cost more on both versions. Keep Lisp as the default.

## Opening an org-glance headline

Pressing `C-x j j` in the [terminal fixture](../../test/bench-glance.py)
opens the Transient menu and chooses Open link. The caller has already
read metadata and disambiguated labels by the time the
[adapter](../../test/bench-glance.el) receives the collection. It offers
up to 100 labels. Typing `z` triggers a substring search. The probe waits
for Vertico to refresh before sending `C-g`. A peer process adds Zebra
before the last timed prompt, changing the expected match count from zero
to one. The fixture only appends rows, so its row count identifies each
generation. A real caller also needs to detect renames and deletions.

After timing, the driver adds two linked headlines titled Twin. Typing
`twin-b` and pressing Return must reach the Open and Materialize actions
with ID `twin-b`. A title filter then excludes both twins. The same
commands must receive `bench-zebra`, and Overview must receive tag
`zebra`. The probe stops at each action boundary before following a link
or opening a view. An unexpected ID or missing refresh fails the run.

The original driver and the adapter produced identical ordered source
fingerprints and decode counts across 1,000 headlines, five warm repeats
and a peer edit. The table shows warm median milliseconds from entry to
`completing-read` until the first display. Each column uses the same
synthetic graph and terminal Vertico version 20261126.1927.

| Command | Original 31.2 | Adapter 31.2 | Original 29.2 | Adapter 29.2 |
|---|---:|---:|---:|---:|
| Open link | 0.82 | 1.01 | 2.18 | 3.63 |
| Overview | 0.28 | 0.56 | 1.12 | 2.08 |
| Materialize | 0.86 | 1.03 | 2.50 | 3.68 |

The extra prompt and query handling added work. Most time elapsed before
the adapter ran. On 31.2, Open already took 33.9 ms to reach the original
prompt. A faster first page requires earlier access to eligible labels.

A subsequent run with 105 headlines and three warm repeats checked the
actual first page against the caller's order during the untimed selections.
Both versions passed with background native compilation disabled. Exit
timings varied widely on 29.2 and one 31.2 repeat missed the exit marker
after cancellation. Treat these runs as exploratory. The adapter stays
in tests.
