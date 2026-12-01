# Engineering principles for the cycle

A small set of rules of thumb that dev-framework's stages apply at named moments. They are tools, not laws: each one says
when it applies, when it does not, and which other principle pushes back on it. The stage skills point at the entries
they need. Nothing here overrides the project owner's own instructions or the test bar.

## Precedence when principles disagree

1. The project owner's explicit instructions and standing rules.
2. Safety of irreversible actions (production data, deploys, deletes, force-pushes, anything a revert cannot undo).
3. The test bar: every exit of a change has a test that goes red when that exit breaks, and a test run that did not
   finish successfully counts as a failure.
4. Speed.

Speed never buys its way past 1–3. When speed is the goal, it comes from removing work and shortening loops, never from
running fewer of the tests the bar requires.

## The principles

### P1. The five-step order: question, delete, simplify, accelerate, automate
Take the steps in this order, because each later step wasted on something an earlier one would have removed is pure loss:
1. **Question each requirement.** Name who asked for it and what breaks without it.
2. **Delete** steps, tasks and parts that nothing depends on. Optional work is deleted by default and re-added if missed.
   If nothing ever has to be re-added, you are not deleting enough.
3. **Simplify** what is left. Never polish a part that step 2 should have removed.
4. **Accelerate the cycle**: shorten the time from change to verdict (see P4).
5. **Automate** last, and only what has stopped changing (see P7).
- **Applies when:** starting a plan, a task brief, a review checklist, or any process that feels slow.
- **Does not apply when:** the requirement is a safety check on an irreversible action (precedence 2), or its origin is
  unknown (P3 first).
- **Pushes back on it:** P2, P3, P8.

### P2. Reversible vs irreversible decisions
Classify the decision before choosing the pace. A reversible one (a branch, a local refactor, a feature behind a flag) is
made fast and corrected later. An irreversible one (a production write, a migration, a merge others build on, deleting
data or history) is verified first, by measurement, not by memory.
- **Applies when:** deciding how much checking a step needs; settling a "go fast" vs "check first" conflict.
- **Signal:** ask "if this is wrong, what does undoing it cost, and who else is affected?"

### P3. Know why a fence is there before removing it
Before deleting a check, guard, sleep, retry or rule you don't understand, find out why it exists (history, blame, the
author, the issue it fixed). If the reason is gone, delete it. If you cannot find a reason, write the test that would show
what it protects, then decide.
- **Applies when:** P1's delete step meets something unexplained.
- **Does not apply when:** the reason is documented and visibly obsolete.
- **Wrong reading:** "tests pass without it." That shows only that no test covers it.

### P4. Make the loop shorter, not the checks fewer
Measure where the time goes before optimising, and optimise only the slowest step. For tests: run only what covers the
change while iterating (for a mutation check, the rows that cover the mutated line), and run the full suite once before
the commit. Cache, parallelise, or drop fixture setup.
- **Applies when:** verification is the bottleneck, or someone says "go fast".
- **Does not apply when:** the proposed speed-up removes required tests, samples mutations, or skips "plumbing" exits.
  That fails precedence 3.

### P5. Test the riskiest assumption first, in the real environment
When later work depends on an unverified fact (an env var reaches a process, an API returns a field, a tool runs a
hook), check it for real before building on it, even when the check needs a person.
- **Applies when:** a plan says "assumed", "should", or cites docs that do not mention the fact; a check costs minutes
  and the work built on it costs days.
- **Order:** schedule that check before the tasks that depend on it, not after.

### P6. Simple working version first
Make one thin path work end to end, then make it right, then make it fast. Complex systems that work grow from simple
ones that worked.
- **Applies when:** building something new, or when a design has many moving parts and nothing runs yet.
- **Does not apply when:** a known performance or safety budget is part of the requirement from the start; then it is a
  requirement, not polish.

### P7. Automate only what has stopped changing
A process that changed several times recently is still being discovered. Write it down, name its steps, and automate
once it holds still. A script for a moving target encodes guesses.
- **Applies when:** someone proposes scripting a manual procedure.

### P8. Would the check still pass if the code were wrong?
For every test and every evidence claim, ask what it shows in the world where the claim is false. If that output is the
same, the test proves nothing. Break the production line on purpose, watch the test go red, restore it. Seed values that
can tell the right answer from the wrong one (not zeros that both agree on).
- **Applies when:** writing or reviewing a test, a mutation spec, a coverage claim, or a "verified" statement in prose.

## Where the stages apply them

| Moment | Principles |
|---|---|
| Writing or reviewing a plan | P1 (question, delete), P5 (order the risky check first), P2 |
| Writing a task brief before dispatch | P1, P4 (name the fast loop and the one full run), P5 |
| During implementation | P4, P6, P3 before any deletion |
| Review | P8, P3, precedence check (did speed cost a required test?) |
| Proposing automation or tooling | P7, P1 step 5 |
| Any action touching production or history | P2 first |
