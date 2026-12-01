# Editorial review and revision brief: XPerl async documentation

Recorded from user feedback on 2026-11-30. The user subsequently requested
that Astra perform the revision while the interpreter fixes were completed.
This is a documentation assignment; it does not authorize implementation
or public API changes.

## Scope

Review and revise:

- `pod/perlasync.pod`
- `pod/perlasynctut.pod`

The existing documents contain a considerable amount of useful technical information. However, they need a substantial editorial and structural revision, not merely a copyediting pass.

The principal problems are:

- Insufficient establishment of the conceptual model.
- Too little distinction between the reference and tutorial voices.
- Excessive reliance on colloquial explanations instead of established technical terminology.
- Insufficient prominence given to XPerl's distinctive execution model.
- An overly abrupt increase in complexity in the tutorial.
- Organization that sometimes reflects the implementation rather than the needs of the reader.

## 1. Intended audience and voice

Both documents should have the clarity, precision and accessibility of good CS-101 course material.

Assume that the reader is already a competent Perl programmer. They may or may not have experience with asynchronous programming in other languages. Do not assume familiarity with XPerl's particular approach.

The two documents should have distinct voices and objectives.

### perlasync: developer to developer

This is the principal reference documentation for XPerl's asynchronous programming model.

It should:

- Be authoritative, precise and technically accessible.
- Define concepts and terminology clearly.
- Describe observable behavior and semantic guarantees.
- Explain the relationship between the various language features.
- Be organized so that a developer can easily locate the answer to a specific question.
- Use concise examples to demonstrate semantics.

It should not read like a tutorial, implementation report, design proposal or collection of API notes.

### perlasynctut: teacher to student

This is an introductory tutorial for asynchronous programming as XPerl exposes it.

It should:

- Establish a motivating problem.
- Introduce concepts incrementally.
- Build the reader's mental model through short, runnable examples.
- Explain what happens during execution and why.
- Demonstrate useful programming idioms.
- Teach the reader how to reason about asynchronous programs.

It should not read like a reference manual with longer examples.

The distinction is not that one document uses technical terminology and the other avoids it. Both should use technical terminology. The tutorial should introduce and explain it more gradually.

## 2. Establish the conceptual model

The existing documents begin explaining tasks and scheduling before sufficiently establishing the underlying programming model.

Introduce and clearly distinguish:

- Synchronous and asynchronous execution.
- Blocking and suspension.
- Concurrency and parallelism.
- Cooperative and preemptive scheduling.
- Tasks and eventual results.
- Suspension and resumption.

Explain why asynchronous programming is useful, particularly for programs that spend substantial amounts of time waiting for external operations.

Make clear that Perl tasks within a driver execute Perl code one at a time, while external operations may make progress concurrently or in parallel.

Use simple ASCII timing diagrams where they materially improve understanding.

Avoid beginning the reference with an extended metaphor involving conversations between clients and servers. Introduce the programming model directly.

The tutorial can motivate the subject with a simple example involving several independent operations that would otherwise spend time waiting sequentially.

## 3. Use proper computer science terminology

The current prose relies too heavily on informal expressions such as:

- Giving another task a turn.
- Putting a task aside.
- Asking for a value.
- Picking up an exception.
- Whose turn it is.

Prefer established terms such as:

- Scheduling.
- Suspension.
- Resumption.
- Awaiting a result.
- Task completion.
- Exception propagation.
- Execution state.

Informal explanations are useful when introducing an unfamiliar concept, but should establish the corresponding technical terminology rather than replace it.

For example, explain that temporarily stopping the execution of a task while preserving its execution state is called suspension. Subsequently use that term.

A CS-101 voice should make technical concepts accessible, not avoid technical vocabulary.

Avoid excessive rhetorical questions, conversational filler and unnecessarily elaborate analogies.

## 4. Explain the task abstraction properly

The existing definition of a task is too narrowly focused on its result.

Explain the distinction between:

- The task object.
- The operation represented by the task.
- The eventual result or exception.
- The execution of Perl code associated with certain tasks.

Not every task represents a separately executing Perl subroutine.

Timers, asynchronous I/O operations, deferred results and invocations of async subroutines all expose the same task abstraction despite having different mechanisms for producing their results.

This is an important architectural strength and should be explained explicitly.

Briefly relate tasks to the familiar concepts of futures and promises so that developers with experience in other languages can transfer their existing knowledge.

Do not introduce unnecessary competing terminology for XPerl's public abstraction.

## 5. Give whole-stack suspension appropriate prominence

This is one of the most important characteristics of XPerl's asynchronous programming model, and the current documentation substantially underemphasizes it.

Both documents should have a dedicated section explaining suspension through ordinary Perl subroutine calls.

Explicitly distinguish two independent concepts:

- Declaring a subroutine async changes its invocation semantics: calling it creates a task.
- Awaiting an unfinished task may suspend the current execution, including execution inside ordinary subroutines.

An ordinary subroutine does not need to be declared async merely because it calls code that awaits something.

Demonstrate this using a small example involving several ordinary Perl subroutine calls, independent of the networking example.

Explain that the active Perl call chain and lexical state are preserved across suspension.

A simple ASCII call-stack diagram would help.

Explain both the advantages and consequences of this model:

- Existing code can be decomposed into ordinary helper subroutines.
- Async declarations are not required throughout the call chain.
- A normal-looking subroutine call may suspend the current task.
- Programmers must account for possible interleaving when accessing shared mutable state.

Do not imply that suspension is possible across arbitrary native call boundaries. Clearly distinguish the programming model from its suspension restrictions.

## 6. Improve the organization of perlasync

Organize the reference around coherent programming concepts rather than presenting a succession of individual features.

A suggested structure is:

    NAME
    SYNOPSIS
    DESCRIPTION
        Asynchronous programming
        Tasks and results
        Concurrency and parallelism
        Cooperative scheduling

    ENABLING ASYNC

    ASYNC SUBROUTINES AND METHODS
        Invocation semantics
        Arguments and return values
        Methods and lexical declarations
        Recursion and multi dispatch

    EXECUTING TASKS
        Drivers and run
        The root task
        Task lifetime and driver membership

    SUSPENDING EXECUTION
        await
        yield
        Suspension through ordinary subroutines
        Blocking operations

    TASK STATES AND RESULTS

    SEQUENTIAL AND CONCURRENT EXECUTION

    ERROR HANDLING

    CANCELLATION
        Cancelling tasks
        Cancellation propagation
        Resource ownership
        Cleanup
        Driver shutdown

    SHARED STATE AND CONCURRENCY

    PRODUCING TASK RESULTS
        Resolved and rejected tasks
        Deferred tasks and resolvers

    ASYNCHRONOUS I/O

    GENERATORS AND ASYNC

    SUSPENSION RESTRICTIONS
        Dynamic localization
        Native call boundaries
        Cleanup and destruction

    TASK API

    PLATFORM AND IMPLEMENTATION NOTES

    SEE ALSO

This structure is a suggestion, not a mandatory table of contents. Exercise editorial judgment.

### Task lifecycle

Give the task lifecycle a coherent explanation rather than introducing the states primarily through the API inventory.

Explain the relationships between pending, waiting, completed and failed tasks, and the separate running predicate.

Distinguish public task states from internal scheduler states and concepts.

Consider an ASCII state-transition diagram, verified against the implementation.

### Drivers and task lifetime

Give run and the root task greater prominence.

Explain:

- What establishes an execution boundary.
- Which tasks participate in a run.
- How tasks created before a run become associated with it.
- When a run terminates.
- What happens to unfinished participating tasks.
- How results and exceptions propagate to synchronous code.

The cancellation of unfinished tasks when the root finishes is an important lifetime-management property, not merely a scheduler detail.

### Sequential versus concurrent execution

Explicitly compare the following programming idioms:

    my $a = await operation_a();
    my $b = await operation_b();

and:

    my $ta = operation_a();
    my $tb = operation_b();

    my $a = await $ta;
    my $b = await $tb;

Explain why the former serializes the operations and the latter permits overlap.

This distinction is fundamental to effective asynchronous programming.

### Shared mutable state

Separate shared-state programming concerns from interpreter suspension restrictions.

Explain that cooperative scheduling does not eliminate race conditions.

Demonstrate how suspending between reading and updating shared state can permit another task to change that state.

Explain the implications of suspension through ordinary subroutine calls.

Do not make atomicity or isolation guarantees beyond those supported by the implementation.

### Localization

Give dynamic localization a clearly identified subsection.

Explain what happens to supported localized bindings across suspension and resumption.

Distinguish supported forms of localization from forms that prevent suspension.

Explain the rationale sufficiently for application programmers to understand how to structure their code, without requiring them to understand Perl's internal save stack.

### Implementation details

Separate observable programming semantics from implementation details.

Information about libuv, polling fallbacks, native workers and platform dependencies is valuable, but should not interrupt the primary explanation of the programming model.

Retain implementation details where they directly affect observable behavior. Otherwise, move them into platform notes or the appropriate module documentation.

## 7. Rebuild the tutorial's pedagogical progression

The existing tutorial introduces concepts in an order that is convenient for demonstrating implementation features, but not necessarily for learning asynchronous programming.

A suggested progression is:

1. Why asynchronous programming is useful.
2. Calling an async subroutine.
3. Task creation and execution with run.
4. Waiting for results with await.
5. Overlapping independent operations.
6. Cooperative scheduling and yield.
7. Suspension through ordinary subroutines.
8. Asynchronous I/O.
9. Exception handling.
10. Root tasks and task lifetimes.
11. Cancellation and cleanup.
12. Shared mutable state.
13. Deferred tasks and resolvers.
14. A complete client/server example.
15. Common mistakes and further reading.

Each section should build on concepts already introduced.

Avoid introducing several unrelated concepts simultaneously.

For each significant example:

- Establish the problem.
- Introduce the relevant concept.
- Present a short, preferably standalone runnable program.
- Show its output or observable behavior.
- Explain the execution sequence.
- Explain why the program behaves that way.
- Generalize the lesson to practical programming.

### Start with timers

Use timers as a simple model for operations that involve waiting.

Demonstrate the difference between sequential and concurrent execution using operations that each take approximately one second.

This gives the reader an immediately observable demonstration of the value of asynchronous programming without requiring networking knowledge.

The existing first greeting example is useful because it demonstrates that creating a task and executing its body are separate events. Retain that lesson.

### Introduce await before yield

Await is the principal programming mechanism most users will encounter.

Explicit yield is useful for explaining cooperative scheduling but should be introduced after the reader understands tasks, waiting and concurrent operations.

The existing yield example is useful and can be retained in a more appropriate position.

### Demonstrate whole-stack suspension separately

Do not make the reader discover this feature halfway through a networking example.

Show how an async subroutine containing an await can be refactored to move the waiting operation into an ordinary helper subroutine.

Extend the example to demonstrate suspension across multiple ordinary Perl calls.

This is an opportunity to teach a distinctive language property through an ordinary programming activity: refactoring.

## 8. Reposition the TCP example

The current client/server example is technically respectable but pedagogically premature.

It requires the reader to understand too many concepts simultaneously:

- TCP sockets and listeners.
- Packed socket addresses.
- Partial reads and writes.
- Byte streams and message framing.
- Handle ownership.
- Timeouts.
- Cleanup.
- Whole-stack suspension.
- Root task termination.

Retain it as a culminating worked example, after the relevant async concepts have been introduced individually.

Before introducing networking, consider a simpler example using asynchronous file operations, subject to the supported platform requirements.

Clearly distinguish ordinary networking concerns from async-specific concerns.

The client/server example should demonstrate how the concepts already taught fit together, rather than serve as the introduction to most of those concepts.

## 9. Introduce failures before cancellation

The tutorial currently introduces cancellation without adequately establishing ordinary asynchronous exception propagation.

First demonstrate that an async subroutine can fail and that the caller observes that failure through await or run.

Introduce ordinary try/catch handling before requiring the reader to understand structured exception diagnostics.

Then introduce cancellation as a separate way in which a task can terminate unsuccessfully.

Explain:

- Why cancellation is useful.
- What happens to the cancelled task.
- What its waiters observe.
- How cancellation affects suspended execution.
- How cleanup is performed.

Do not conflate cancelling a waiter, cancelling the awaited task and stopping the underlying external operation.

These are distinct operations with potentially different consequences.

## 10. Establish a coherent ownership and cleanup model

The distinction between awaiting an operation and owning it is particularly important.

Explicitly explain that awaiting a task does not imply ownership of that task.

Cancelling one waiter must not be presented as automatically cancelling an operation that may be shared by other waiters.

Explain why owned resources may need explicit cleanup and cancellation.

Introduce defer as a general mechanism for scope-exit cleanup before relying on it in more complicated examples.

Explain why placing cleanup code at the end of a subroutine is insufficient when execution can end through failure or cancellation.

Distinguish synchronous cleanup from cleanup that requires further asynchronous execution.

Do not imply that cancellation reverses external side effects or necessarily interrupts an already executing system call.

## 11. Simplify the introduction to deferred tasks

Deferred tasks and resolvers are currently introduced through modifications to the earlier networking example.

Introduce them through a small standalone program first.

Establish:

- The distinction between the consumer and producer interfaces.
- Why the consumer receives a task.
- Why the producer receives a resolver.
- How a result can become available independently of a subroutine's return.
- What happens when a result is resolved, rejected or abandoned.

After establishing these concepts, the existing server-readiness example becomes a useful practical demonstration.

Prefer complete runnable examples over instructions requiring several scattered modifications to an earlier long program.

## 12. Teach programmers how to reason about common mistakes

Include a tutorial section explaining common errors and their consequences:

- Awaiting independent operations immediately and unintentionally serializing them.
- Using ordinary sleep or blocking I/O inside tasks.
- Assuming asynchronous execution implies parallel CPU execution.
- Assuming ordinary subroutines cannot suspend.
- Returning from the root before required work has finished.
- Assuming cancellation automatically propagates to awaited operations.
- Accessing shared mutable state across suspension points.
- Performing potentially suspending operations during synchronous cleanup.
- Starving other tasks with long CPU-bound calculations.

The objective is to teach reasoning, not merely to provide a list of prohibitions.

## 13. Preserve existing technical content

Do not discard important semantic information in the interest of readability.

In particular, retain or appropriately relocate information concerning:

- Deferred execution of async bodies.
- Scalar return context.
- Argument aliasing.
- Method receiver retention.
- Lexical declarations.
- Recursion and __SUB__ behavior.
- Multi dispatch timing.
- Repeated awaits.
- Task states and predicates.
- Root lifetime and driver membership.
- Shutdown and exception precedence.
- Cancellation semantics.
- Resolver abandonment.
- I/O ownership and partial progress.
- Timeout semantics.
- TLS ownership and failure behavior.
- Generator integration.
- Dynamic localization.
- Native suspension boundaries.

Maintain a sensible division of responsibility between the principal documents and the individual module references.

perlasync should establish the language-level programming model and observable semantics.

perlasynctut should teach normal programming idioms.

The individual module references should contain detailed API contracts, parameter descriptions, specialized edge cases and platform requirements.

Use cross-references to avoid unnecessary duplication.

## 14. Technical verification

This assignment concerns documentation, not changes to the async implementation or public APIs.

Verify semantic descriptions against the current implementation and tests. Do not infer guarantees simply because they would make the documentation easier to write.

Where a behavior is unclear, inconsistent or insufficiently specified, identify it for review.

Run all complete examples against the current XPerl build.

Verify:

- Required pragmas and imports.
- Syntax and execution.
- Displayed output.
- Claims about execution order.
- Exception handling.
- Cancellation behavior.
- Cleanup behavior.

Avoid fragile examples that depend on precise timings or scheduling behavior that is not guaranteed.

Check POD syntax, formatting and cross-references. Inspect the rendered documentation.

## 15. Acceptance criteria

The revision should be considered successful when:

- A competent Perl programmer can read the tutorial sequentially and develop an accurate mental model of XPerl async.
- A programmer familiar with another asynchronous programming model can quickly identify the distinctive properties of XPerl's approach.
- The reference is authoritative, logically organized and easy to consult.
- Both documents use precise, consistent computer science terminology.
- The tutorial teaches concepts through progressively more sophisticated examples.
- The reference explains semantic guarantees rather than unnecessarily emphasizing implementation mechanisms.
- Whole-stack suspension, task lifetime, cancellation and ownership receive appropriate prominence.
- Existing important technical information remains accessible.
- All runnable examples have been validated.

Exercise editorial judgment. The proposed structures are guidance, not rigid requirements.

Do not mechanically expand both documents to cover every point at equal length. Aim for clarity, coherence and appropriate information density rather than exhaustiveness for its own sake.

Provide a summary of the changes, any semantic ambiguities discovered, and the results of example and POD validation.

## Review qualification

This feedback is based on a review of the two existing POD documents on the xperl/main branch. It is an editorial and pedagogical assessment, not an independent audit of the implementation. All proposed semantic explanations should be verified against the source and tests.
