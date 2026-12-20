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
startup error leaves the initial choices available and reports the error in
Emacs. The next invocation starts its own request.

Only accepted choices enter Firstpick's in-memory history. Each source retains
up to the configured number of context and label pairs. Repeating the same
choice in a context moves it to the front. History uses recency, with no
frequency counter or disk storage. Emacs maintains its own minibuffer history.

## Verification

Try the [timer example](../../README.org) and run the [ERT cases](../../test/test-firstpick.el)
with [make check](../../Makefile). The [roadmap](../../ROADMAP.org) describes
experiments with larger collections.

### Performance checks

On a push or pull request, [CI](../../.github/workflows/check.yml) runs
source tests, then compiles a private copy and runs the same contracts on
bytecode. A first-page scan beyond 100 entries fails the bounded-work test.
A duplicate-heavy delivery exercises the cost of merging results in order.

The [benchmark](../../test/bench-firstpick.el) then checks each result
against its fixture and emits JSON. Fixture construction and verification
run outside the timed operations. The [development guide](../../README.org)
explains how to apply the same driver to an earlier revision. A failing
contract stops the job. Raw timings support review across matched runs.
