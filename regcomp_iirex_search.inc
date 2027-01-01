/*
 *     "Yes, of course there is a way," the ship said.
 *     "Many ways, in fact, though they are all unlikely,
 *     near impossible."
 *
 *     [Iain M. Banks, _The Player of Games_, GOU Limiting Factor]
 */

/* Planning alternatives and the search for a match.
 *
 * A long subject can offer a great many starting positions. Ruling
 * out most of them cheaply can save more work than making each
 * attempt faster. Both kinds of shortcut have the same obligation.
 * Preserve which match wins, including its captures and any effects
 * of earlier attempts that the pattern can observe.
 *
 * iirex_plan_alternatives() chooses how to implement each choice.
 * For example, a trie can share the work of matching several words.
 * The emitter consults tree->choices when laying out the branches.
 *
 * iirex_plan_search() asks where the executor can avoid trying the
 * program at all. Anchors restrict where to start. A start class
 * limits the possible first characters. Up to two "check" words
 * can rule out a match if required text is missing, one at a fixed
 * offset from the start of the match and one at a range of offsets.
 * A "tail" check places that text just before an end anchor.
 *
 * A check must hold on every successful path. Even that can be too
 * strong if a failed attempt matters. On "AAB", A(*COMMIT)B fails
 * at the first A and the verb prevents a retry. Checking for B at
 * offset one would skip the first A and allow a match at the second.
 * Code blocks can also observe a failed attempt.
 *
 * iirex_install_search() in regcomp_iirex_emit.inc turns tree->search
 * into fields of the regexp that regexec.c reads. */

/* Terms used in this file
 *
 * A word is a piece of literal text. Even "!!!" is a word here.
 * A run of words joins text across nodes or iterations. The runs
 * can overlap. In a(b){2,3}c the first two b's follow "a" to give
 * "abb" and the last two precede "c" to give "bbc".
 *
 * iirex_plan_runs() deals with a different kind of run. A leading
 * repeat can let the executor skip starts within a run of subject
 * characters that all pass the same test.
 *
 * A unit is text we can repeat to describe a longer word. In
 * (?:ab|abab) both arms consist of copies of the unit "ab".
 * A column is one character position shared across arms. In ab|cb
 * column zero differs but column one is always 'b'.
 *
 * Edge words are required text at the beginning and end of a body.
 * The edges in regcomp_iirex_edges.inc answer a different question.
 * They collect possible first or last characters for the rewriter.
 * For example, [ab]c has no fixed first letter but its first
 * character must belong to [ab]. The search planner calls possible
 * first characters of a match its initials.
 *
 * A word prefix is leading text. The search prefix, [0, prefix_end),
 * is a range of node indices. Even a node that contributes no text
 * can end that range, as (*COMMIT) does above. */

/* 'required' describes the route through the syntax tree. A mandatory
 * child of a required sequence inherits it, but no one arm of a choice
 * between several arms does. This walk ignores early exits. In
 * a(*ACCEPT)b both letters are marked required, but the search prefix
 * ends before the verb. Only the 'a' can supply a check.
 *
 * A forward scan relying on 'required' must stay within a safe prefix.
 * iirex_choose_literals() can extend it past a lookbehind-local ACCEPT.
 * iirex_plan_search() allows iirex_word_runs() to walk the entire tree
 * only when prefix_end covers it and the flags permit it. */
struct iirex_position {
    iirex_width offset;
    U32 repeat_end;      /* A literal span cannot cross a loop exit. */
    bool required;
    bool tail;
    bool last_tail;      /* Only the last copy of this text meets the anchor */
    bool unbounded_tail; /* The last copy can be arbitrarily far from the first */
    U32 tail_anchor;     /* The end anchor that the last copy meets */
};

/* Walk parents before children so the starting offset of a subtree
 * is known on entry. Offsets count characters from the match start
 * to the first iteration. To reach the next sibling in a sequence,
 * advance by the width of the full repeat. For example, in (ab){2}c
 * the b first occurs at offset one and c at offset four.
 *
 * 'groups' marks the groups that are called, if it is not NULL. What is in
 * one of them gets its place in the group, as for a call. */
static void
S_iirex_positions(const struct iirex_tree *tree, const iirex_width_entry *widths,
                  const U32 *groups, iirex_position *positions)
{
    PERL_ARGS_ASSERT_IIREX_POSITIONS;

    positions[0].required = TRUE;
    for (U32 id = 0; id < tree->count; id++) {
        const iirex_node *node = tree->nodes[id];
        if (id + 1 == node->after)
            continue;
        /* Arms share a starting offset. Only a sole arm is required,
         * and assertion and conditional bodies have their own paths. */
        const bool sequence = node->kind == NU_SEQUENCE;
        const bool called = groups && groups[id];
        const bool required = (called || positions[id].required)
            && (sequence || (node->kind != NU_ASSERTION
                             && node->kind != NU_CONDITIONAL
                             && tree->nodes[id + 1]->after == node->after));
        iirex_width offset = positions[id].offset;
        if (called)
            offset.min = offset.max = 0;
        for (U32 child = id + 1; child < node->after;
             child = tree->nodes[child]->after)
        {
            const iirex_node *part = tree->nodes[child];
            positions[child].offset = offset;
            positions[child].repeat_end = node->quantified
                                         ? node->after : positions[id].repeat_end;
            positions[child].required = required && part->repeat_min
                                      && part->repeat_min <= part->repeat_max;
            if (!sequence)
                continue;
            iirex_width width = iirex_quantified_width(
                                              part, widths[child].body, FALSE);
            /* An ACCEPT can end a possessive repeat in any iteration. For
             * an atomic group the width of the body allows for that. */
            if (part->quantifier_mode == NU_POSSESSIVE && part->repeat_max
                && tree->features.accepts)
                width.min = MIN(width.min, widths[child].accept_min);
            offset.min += MIN(width.min, OPTIMIZE_INFTY - offset.min);
            offset.max += MIN(width.max, OPTIMIZE_INFTY - offset.max);
        }
    }
}

/* The node of the group that a call enters, or zero for the whole pattern. */
static U32
S_iirex_call_body(const struct iirex_tree *tree, const iirex_node *call)
{
    PERL_ARGS_ASSERT_IIREX_CALL_BODY;

    const U32 target = IIREX_REF(call).target;
    return target ? tree->captures[target].node : 0;
}

/* Number the parts of the pattern that can lead back to themselves through
 * calls, with or without taking text. Two nodes get the same number if each
 * can lead to the other. So a call leads back to itself if it has the number
 * of the group that it enters. 'skipped' marks the nodes that are not run
 * when their parent is.
 *
 * This is Tarjan's algorithm for strongly connected components, where the
 * edges go from a node to its children and from a call to its group. It takes
 * linear time. from[] stands in for the C stack, as iirex_width_entry does. */
static void
S_iirex_call_cycles(pTHX_ const struct iirex_tree *tree, const U8 *skipped,
                    U32 *cycle)
{
    PERL_ARGS_ASSERT_IIREX_CALL_CYCLES;

    iirex_node * const *nodes = tree->nodes;
    const U32 none = tree->count;
    U32 *order;         /* When each node was first seen, from one */
    U32 *low;           /* The earliest open node that it leads to */
    U32 *next;          /* The edge to follow next, or none */
    U32 *from;
    U32 *open;          /* Seen, but without a number yet */
    U32 seen = 0, opened = 0;

    ENTER;
    Newxz(order, none, U32);
    SAVEFREEPV(order);
    Newx(low, none, U32);
    SAVEFREEPV(low);
    Newx(next, none, U32);
    SAVEFREEPV(next);
    Newx(from, none, U32);
    SAVEFREEPV(from);
    Newx(open, none, U32);
    SAVEFREEPV(open);

    for (U32 root = 0; root < none; root++) {
        U32 id = root;
        U32 parent = none;
        if (order[root])
            continue;
        for (;;) {
            const iirex_node *node = nodes[id];
            const bool call = node->kind == NU_CALL;
            if (!order[id]) {
                order[id] = low[id] = ++seen;
                open[opened++] = id;
                from[id] = parent;
                next[id] = call ? iirex_call_body(tree, node)
                         : id + 1 < node->after ? id + 1 : none;
            }
            const U32 to = next[id];
            if (to != none) {
                next[id] = call || nodes[to]->after >= node->after
                         ? none : nodes[to]->after;
                if (!call && skipped[to])
                    continue;
                if (!order[to]) {
                    parent = id;
                    id = to;
                }
                else if (!cycle[to])
                    low[id] = MIN(low[id], order[to]);
                continue;
            }
            if (low[id] == order[id]) {
                U32 member;
                do {
                    member = open[--opened];
                    cycle[member] = order[id];
                } while (member != id);
            }
            if (from[id] == none)
                break;
            low[from[id]] = MIN(low[from[id]], low[id]);
            id = from[id];
        }
    }
    LEAVE;
}

/* A group that is called again at the same position, before the first call
 * has returned, dies with "Infinite recursion in regex". To the caller of
 * the match that is a result like any other, so no start may be left out
 * where the attempt would get that far. In (a|(?1)b) every match has an 'a',
 * and yet "c" has to die.
 *
 * Find the calls that can lead there, and treat them as a verb is treated.
 * Only what an attempt needs before such a call may be required of the
 * subject. prefix_end is lowered to the first of these calls. The return
 * value is the least text in front of any of them, or OPTIMIZE_INFTY if
 * there is none. A recursion that always takes text before it calls again,
 * as in (\((?1)*\)), is not one of them and changes nothing.
 *
 * The test of a property that is not defined can die too, if there is a
 * character to test. So it is treated in the same way, and with it a call to
 * a group that has such a test. This stays so when the property is defined
 * by the time of the match, as the plan is made only once.
 *
 * Think of an edge from each node to every child that can run before the
 * node has taken any text, and from each call to the group that it calls. A
 * recursion without progress is a cycle of these edges. Take away the nodes
 * without an edge, until each one left has an edge to another that is left.
 * Those are the nodes that can get to such a cycle.
 *
 * A lookbehind can go back over text that was taken before it, so this does
 * not say anything about a call in one. There any way back to the call
 * counts. */
static SSize_t
S_iirex_plan_dying_calls(pTHX_ struct iirex_tree *tree, const iirex_position *pos)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_DYING_CALLS;

    iirex_node * const *nodes = tree->nodes;
    const U32 count = tree->count;
    SSize_t least = OPTIMIZE_INFTY;
    U8 *skipped;        /* Not run when the parent is, in a call */
    bool *dies;         /* Running the node can end in the error */
    U32 *edges;         /* How many edges are left from each node */
    U32 *first_call;    /* The calls to each group, as linked lists */
    U32 *next_call;
    U32 *queue;
    U32 queued = 0;

    ENTER;
    Newxz(skipped, count, U8);
    SAVEFREEPV(skipped);
    Newxz(dies, count, bool);
    SAVEFREEPV(dies);
    Newxz(edges, count, U32);
    SAVEFREEPV(edges);
    Newxz(first_call, count, U32);
    SAVEFREEPV(first_call);
    Newxz(next_call, count, U32);
    SAVEFREEPV(next_call);
    Newx(queue, count, U32);
    SAVEFREEPV(queue);

#define IIREX_FIRST_EDGE(i) \
    ((i) && !skipped[i] && pos[i].offset.min == pos[nodes[i]->parent].offset.min)

    for (U32 i = 0; i < count; i++) {
        if (nodes[i]->kind == NU_CALL) {
            const U32 body = iirex_call_body(tree, nodes[i]);
            next_call[i] = first_call[body];
            first_call[body] = i;
            edges[i] = 1;
        }
    }
    for (U32 i = 0; i < count; i++) {
        const iirex_node *node = nodes[i];
        if (node->repeat_max < MAX(node->repeat_min, 1))
            skipped[i] = 1;
        if (node->kind == NU_CONDITIONAL) {
            const U8 predicate = IIREX_REF(node).predicate;
            U32 arm = i + 1;
            /* In a call (?(R)...) always takes its first arm. So does
             * (?(R1)...) if only a call to group 1 can lead to it. With
             * a branch reset the number can mean more than one group, and
             * there need not be a group with that number. */
            bool in_call = predicate == NU_TEST_ANY_RECURSION
                        || (predicate == NU_TEST_RECURSION
                            && tree->single_captures
                            && IIREX_REF(node).target <= nodes[0]->last_capture);
            if (in_call && predicate == NU_TEST_RECURSION) {
                const U32 body = iirex_call_body(tree, node);
                for (U32 up = i; up && in_call; ) {
                    up = nodes[up]->parent;
                    in_call = up == body || !first_call[up];
                }
            }
            if (in_call)
                arm = nodes[arm]->after;
            if (in_call || predicate == NU_DEFINE) {
                for (; arm < node->after; arm = nodes[arm]->after)
                    skipped[arm] = 1;
            }
        }
        if (IIREX_FIRST_EDGE(i))
            edges[node->parent]++;
    }

    for (U32 i = 0; i < count; i++)
        if (!edges[i])
            queue[queued++] = i;
    while (queued) {
        const U32 i = queue[--queued];
        if (IIREX_FIRST_EDGE(i) && !--edges[nodes[i]->parent])
            queue[queued++] = nodes[i]->parent;
        for (U32 call = first_call[i]; call; call = next_call[call])
            if (!--edges[call])
                queue[queued++] = call;
    }
#undef IIREX_FIRST_EDGE

    U32 *cycle = NULL;          /* Made for the first call in a lookbehind */
    U32 behind = 0;             /* The end of the lookbehind that we are in */
    for (U32 i = 0; i < count; i++) {
        if (iirex_is_lookbehind(nodes[i]))
            behind = MAX(behind, nodes[i]->after);
        dies[i] = edges[i] || iirex_is_late_set(tree, nodes[i]);
        if (nodes[i]->kind == NU_CALL && i < behind) {
            if (!cycle) {
                Newxz(cycle, count, U32);
                SAVEFREEPV(cycle);
                iirex_call_cycles(tree, skipped, cycle);
            }
            if (cycle[i] == cycle[iirex_call_body(tree, nodes[i])])
                dies[i] = true;
        }
        if (dies[i])
            queue[queued++] = i;
    }

    /* The error also ends whatever led to it, with or without text. */
    while (queued) {
        const U32 i = queue[--queued];
        if (i && !skipped[i] && !dies[nodes[i]->parent]) {
            dies[nodes[i]->parent] = true;
            queue[queued++] = nodes[i]->parent;
        }
        for (U32 call = first_call[i]; call; call = next_call[call]) {
            if (!dies[call]) {
                dies[call] = true;
                queue[queued++] = call;
            }
        }
    }

    /* Now for those that the pattern gets to without a call. A lookaround
     * can get to one before the match has taken any of the text in front of
     * it, and a lookbehind can do so with no more text than there is before
     * it. */
    U32 around = 0;             /* The end of a lookaround at the start */
    SSize_t behind_offset = 0;
    behind = 0;
    for (U32 i = 1; i < count; i++) {
        const iirex_node *node = nodes[i];
        if (node->repeat_max < MAX(node->repeat_min, 1)
            || (node->kind == NU_CONDITIONAL
                && IIREX_REF(node).predicate == NU_DEFINE))
        {
            i = node->after - 1;
            continue;
        }
        /* Outside of a call the first arm of (?(R1)...) is never taken.
         * That of (?(R)...) is, if the pattern is run by a (??{...}). */
        if (node->kind == NU_CONDITIONAL
            && IIREX_REF(node).predicate == NU_TEST_RECURSION)
        {
            i = nodes[i + 1]->after - 1;
            continue;
        }
        if (node->kind == NU_ASSERTION && !pos[i].offset.min)
            around = MAX(around, node->after);
        if (iirex_is_lookbehind(node) && i >= behind) {
            behind = node->after;
            behind_offset = pos[i].offset.min;
        }
        const bool late = iirex_is_late_set(tree, node);
        if (!late && (node->kind != NU_CALL || !dies[i]))
            continue;
        const SSize_t offset = i < behind ? behind_offset : pos[i].offset.min;
        tree->search.prefix_end = MIN(tree->search.prefix_end, i);
        /* At the end of the subject the test of a property just fails. */
        least = MIN(least, offset + (late && i >= behind
                                      && offset < OPTIMIZE_INFTY));
        if (i < around || !offset)
            tree->search.dies_at_start = true;
    }
    LEAVE;
    return least;
}

typedef struct {
    SSize_t length;
    U32 slot;           /* Position in the heap, or zero when absent */
} iirex_effect_entry;

typedef struct {
    iirex_effect_entry *entries;
    U32 *nodes;         /* Heap positions start at one */
    U32 used;
} iirex_effect_heap;

static void
S_iirex_effect_offer(iirex_effect_heap *heap, U32 id, SSize_t length)
{
    iirex_effect_entry *const entry = &heap->entries[id];
    if (length >= entry->length)
        return;

    U32 slot = entry->slot ? entry->slot : ++heap->used;
    while (slot > 1) {
        const U32 above = heap->nodes[slot / 2];
        if (heap->entries[above].length <= length)
            break;
        heap->nodes[slot] = above;
        heap->entries[above].slot = slot;
        slot /= 2;
    }
    heap->nodes[slot] = id;
    entry->slot = slot;
    entry->length = length;
}

static U32
S_iirex_effect_take(iirex_effect_heap *heap)
{
    const U32 first = heap->nodes[1];
    const U32 last = heap->nodes[heap->used--];
    const SSize_t length = heap->entries[last].length;
    U32 slot = 1;

    while (slot <= heap->used / 2) {
        U32 child = slot * 2;
        if (child < heap->used
            && heap->entries[heap->nodes[child + 1]].length
                < heap->entries[heap->nodes[child]].length)
            child++;

        const U32 next = heap->nodes[child];
        if (length <= heap->entries[next].length)
            break;
        heap->nodes[slot] = next;
        heap->entries[next].slot = slot;
        slot = child;
    }
    if (heap->used) {
        heap->nodes[slot] = last;
        heap->entries[last].slot = slot;
    }
    heap->entries[first].slot = 0;
    return first;
}

/* Return the parent when inline execution can reach this node. A call
 * can still enter a group that is skipped at its definition. */
static U32
S_iirex_effect_parent(const struct iirex_tree *tree, U32 id)
{
    const iirex_node *node = tree->nodes[id];
    if (!id || node->repeat_max < MAX(node->repeat_min, 1))
        return tree->count;
    const iirex_node *parent = tree->nodes[node->parent];
    if (parent->kind == NU_CONDITIONAL && IIREX_REF(parent).predicate == NU_DEFINE)
        return tree->count;
    return node->parent;
}

/* An unnamed FAIL has no successful way and cannot report a name.
 * Keep its existing search barriers when host code is present: a block
 * reached before a failed suffix can throw. A named FAIL can report a name. */
static bool
S_iirex_search_effect(const struct iirex_tree *tree, const iirex_node *node)
{
    return node->kind == NU_EVAL
        || (node->kind == NU_VERB
            && (IIREX_VERB(node) != NU_FAIL || IIREX_LABEL(node)
                || tree->search.has_code));
}

/* Conservatively mark each node from which a verb with an effect or host
 * code can be reached. Definitions do not run in place, but a call can
 * enter one. Work backwards through parents and calls to handle cycles. */
static void
S_iirex_reachable_effects(pTHX_ const struct iirex_tree *tree, bool *effects)
{
    const U32 count = tree->count;
    U32 *first_call, *next_call, *queue;
    U32 used = 0;

    ENTER;
    Newxz(first_call, count, U32);
    SAVEFREEPV(first_call);
    Newxz(next_call, count, U32);
    SAVEFREEPV(next_call);
    Newx(queue, count, U32);
    SAVEFREEPV(queue);

    for (U32 i = 0; i < count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (node->kind == NU_CALL) {
            const U32 body = iirex_call_body(tree, node);
            next_call[i] = first_call[body];
            first_call[body] = i;
        }
        if (S_iirex_search_effect(tree, node)) {
            effects[i] = true;
            queue[used++] = i;
        }
    }
    while (used) {
        const U32 id = queue[--used];
        const U32 parent = S_iirex_effect_parent(tree, id);
        if (parent != count && !effects[parent]) {
            effects[parent] = true;
            queue[used++] = parent;
        }
        for (U32 call = first_call[id]; call; call = next_call[call]) {
            if (!effects[call]) {
                effects[call] = true;
                queue[used++] = call;
            }
        }
    }
    LEAVE;
}

/* A lookbehind can reach an effect using text before its own position.
 * Find such assertions first, so that a distance read inside one never
 * has to be reduced to zero partway through the ordered walk. */
static void
S_iirex_effect_lookbehinds(pTHX_ const struct iirex_tree *tree,
                           const U32 *first_call, const U32 *next_call,
                           iirex_effect_heap *heap)
{
    bool *seen;
    U32 *pending;
    U32 used = heap->used;
    ENTER;
    Newxz(seen, tree->count, bool);
    SAVEFREEPV(seen);
    Newx(pending, tree->count, U32);
    SAVEFREEPV(pending);

    for (U32 j = 0; j < used; j++) {
        const U32 id = heap->nodes[j + 1];
        pending[j] = id;
        seen[id] = true;
    }
    while (used) {
        const U32 id = pending[--used];
        if (iirex_is_lookbehind(tree->nodes[id]))
            S_iirex_effect_offer(heap, id, 0);

        const U32 parent = S_iirex_effect_parent(tree, id);
        if (parent != tree->count && !seen[parent]) {
            seen[parent] = true;
            pending[used++] = parent;
        }
        for (U32 call = first_call[id]; call; call = next_call[call]) {
            if (!seen[call]) {
                seen[call] = true;
                pending[used++] = call;
            }
        }
    }
    LEAVE;
}

/* A start can report a name before enough text for a match has been seen.
 * Work back from the named verbs to the pattern entry in order of increasing
 * distance. Each parent or call adds a nonnegative distance, so a node that
 * leaves the heap already has its least length.
 *
 * A block that returns a pattern does not count, although that pattern could
 * have a name or an error in it. The old compiler does not run it either for
 * a start with too little text left. */
static SSize_t
S_iirex_effect_min(pTHX_ const struct iirex_tree *tree,
                   const iirex_position *pos, bool has_lookbehind)
{
    const U32 count = tree->count;
    iirex_node * const *nodes = tree->nodes;
    U32 *first_call;
    U32 *next_call;
    iirex_effect_heap heap = { 0 };

    ENTER;
    Newxz(heap.entries, count, iirex_effect_entry);
    SAVEFREEPV(heap.entries);
    Newx(heap.nodes, (Size_t)count + 1, U32);
    SAVEFREEPV(heap.nodes);
    Newxz(first_call, count, U32);
    SAVEFREEPV(first_call);
    Newx(next_call, count, U32);
    SAVEFREEPV(next_call);

    for (U32 i = 0; i < count; i++) {
        const iirex_node *node = nodes[i];
        heap.entries[i].length = OPTIMIZE_INFTY;
        if (node->kind == NU_CALL) {
            const U32 body = iirex_call_body(tree, node);
            next_call[i] = first_call[body];
            first_call[body] = i;
        }
        else if (node->kind == NU_VERB && IIREX_LABEL(node))
            S_iirex_effect_offer(&heap, i, 0);
    }
    if (has_lookbehind && heap.used)
        S_iirex_effect_lookbehinds(aTHX_ tree, first_call, next_call, &heap);

    while (heap.used) {
        const U32 id = S_iirex_effect_take(&heap);
        if (!id)
            break;

        const SSize_t length = heap.entries[id].length;
        const U32 parent = S_iirex_effect_parent(tree, id);
        if (parent != count && !iirex_is_lookbehind(nodes[parent])) {
            const SSize_t before = pos[id].offset.min - pos[parent].offset.min;
            S_iirex_effect_offer(&heap, parent,
                                 before + MIN(length, OPTIMIZE_INFTY - before));
        }
        for (U32 call = first_call[id]; call; call = next_call[call])
            S_iirex_effect_offer(&heap, call, length);
    }

    const SSize_t result = heap.entries[0].length;
    LEAVE;
    return result;
}

static void
S_iirex_plan_start_min(pTHX_ RExC_state_t *pRExC_state,
                       const iirex_position *pos)
{
    struct iirex_tree *tree = pRExC_state->iirex;
    SSize_t least = OPTIMIZE_INFTY;
    if ((RExC_seen & REG_RECURSE_SEEN) || tree->features.late_sets)
        least = iirex_plan_dying_calls(tree, pos);
    if (tree->features.named_verbs) {
        const SSize_t effect = S_iirex_effect_min(aTHX_ tree, pos,
                                                  cBOOL(RExC_seen & REG_LOOKBEHIND_SEEN));
        least = MIN(least, effect);
    }
    if (IIREX_PENDING_FOLD(tree))
        least = least / 3 + cBOOL(least % 3);
    tree->width.min = MIN(tree->width.min, least);
}

/* How far m//g backs up for a \G. See Perl_iirex_measure_gpos(). */
#ifdef PERL_LEGACY_GLOBAL_MATCH_PROGRESS
#  define IIREX_FARTHEST_GPOS 0     /* Go by the first pass alone */
#else
#  define IIREX_FARTHEST_GPOS 1
#endif

/* A required \G at a fixed character offset determines the only start
 * that can match. An earlier start still matters if a verb can run there
 * before the \G, since it can end the whole search. In /(*COMMIT)\Gb/
 * without /g the first attempt is at the start of the string. The offset
 * then only says how far m//g has to back up.
 *
 * It matters too if the start can lead to another \G and then to a
 * (*COMMIT) or (*SKIP). With pos() at 2 on "bbba", no match of
 * /(?=\G|.(*COMMIT)\Ga)\G/g can begin at 1, but the attempt there passes
 * the \G in the lookahead and backs into the (*COMMIT), which ends the
 * search. With such a verb the required \G decides alone only if no other
 * \G can be farther from the start of a match. Later starts do not
 * matter, since no match can begin there.
 *
 * The first \G on a way can also be nearer to the start than the required
 * one, as in /(?:\G|(?{ f() })\G)a\G/. Then nothing can match, and m//g
 * must not run the block at the character before pos().
 *
 * Otherwise the executor may need to back up as far as the greatest
 * distance to a \G, but must still try later starts. A prefix without
 * a limit needs the full search range.
 * Return true if all the \G nodes are marked required. An earlier
 * (*ACCEPT) sets can_accept below and rules out using a later
 * \G to anchor the match. */
static bool
S_iirex_plan_gpos(struct iirex_tree *tree, const iirex_position *pos,
                  bool cuts)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_GPOS;

    iirex_search_plan *plan = &tree->search;
    bool floating = FALSE;
    bool fixed = FALSE;
    bool can_accept = FALSE;
    bool all_required = TRUE;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (node->kind == NU_VERB && IIREX_VERB(node) == NU_ACCEPT)
            can_accept = TRUE;
        if (node->kind != NU_ANCHOR || node->op != GPOS)
            continue;
        if (!pos[i].required)
            all_required = FALSE;
        if (fixed)                              /* the first one decides */
            continue;
        iirex_width offset = pos[i].offset;
        /* A fold can shorten a nonempty prefix. Its width still bounds
         * how far the search backs up, but cannot fix the starting point. */
        if (IIREX_PENDING_FOLD(tree))
            offset.min = 0;
        if (offset.min != offset.max || offset.max == OPTIMIZE_INFTY)
            floating = TRUE;
        else if (pos[i].required && !can_accept) {
            fixed = TRUE;
            if (i < plan->prefix_end)
                plan->anchors |= PREGf_ANCH_GPOS;
            plan->gofs = offset.min;
            continue;
        }
        else
            plan->gofs = MAX(plan->gofs, (STRLEN)offset.min);
    }
    if (!IIREX_FARTHEST_GPOS) {
        if (fixed)
            return all_required;
    }
    else {
        const STRLEN distance = tree->gpos_distance;
        const STRLEN in_bytes = tree->gpos_byte_distance;
        if (fixed && in_bytes >= plan->gofs && (!cuts || distance == plan->gofs))
            return all_required;
        plan->anchors &= ~PREGf_ANCH_GPOS;
        floating = tree->gpos_distance == OPTIMIZE_INFTY;
        plan->gofs = distance;
        /* If it does not fit, go by the greater one. */
        if (in_bytes != distance && in_bytes < U32_MAX)
            plan->byte_gofs = (U32)in_bytes + 1;
    }
    if (floating) {
        plan->anchors |= PREGf_GPOS_FLOAT;
        plan->gofs = 0;
    }
    return all_required;
}

/* Only an anchor reached before consuming any text can constrain
 * the start this way. In /\n?^x/m the anchor can succeed at offset
 * zero on "x" and at offset one on "\nx". */
static U32
S_iirex_start_anchors(const struct iirex_tree *tree, const iirex_position *pos,
                      U32 limit)
{
    PERL_ARGS_ASSERT_IIREX_START_ANCHORS;

    U32 anchors = 0;
    iirex_node * const *nodes = tree->nodes;
    for (U32 i = 0; i < limit; i++) {
        const iirex_node *node = nodes[i];
        if (!pos[i].required || pos[i].offset.max)
            continue;

        /* Every arm of a choice at the start can open with the same
         * anchor, as in (?:^abc|^def). No arm is then on every path,
         * but the anchor is. A positive lookahead tests the start
         * itself, so its arms count the same way, even a single one
         * as in (?=^)abc. A negative lookahead says where the start
         * is not, and a lookbehind tests an earlier position. */
        const bool lookaround = node->kind == NU_ASSERTION;
        if (lookaround && IIREX_ASSERTION(node) != NU_POSITIVE_LOOKAHEAD)
            continue;
        if (i + 1 < limit && node->repeat_min
            && (nodes[i + 1]->after < node->after
                || (lookaround && nodes[i + 1]->kind == NU_SEQUENCE)))
        {
            U8 op = 0;
            U32 arm = i + 1;
            for (; arm < node->after; arm = nodes[arm]->after) {
                const iirex_node *first = arm + 1 < nodes[arm]->after
                                        ? nodes[arm + 1] : NULL;
                if (!first || first->kind != NU_ANCHOR || !first->repeat_min
                    || (first->op != SBOL && first->op != MBOL)
                    || (op && first->op != op))
                    break;
                op = first->op;
            }
            if (arm >= node->after && op)
                anchors |= op == SBOL ? PREGf_ANCH_SBOL : PREGf_ANCH_MBOL;
            continue;
        }

        if (node->kind != NU_ANCHOR)
            continue;
        if (node->op == SBOL)
            anchors |= PREGf_ANCH_SBOL;
        else if (node->op == MBOL)
            anchors |= PREGf_ANCH_MBOL;
    }
    return anchors;
}

/* Tail floor.
 *
 * In /^\s+|\s+$/ the first arm can only match at the start of the
 * subject and the second only where the last run of spaces begins,
 * yet a start class sends the executor to every space on the way. The
 * plan records enough for the executor to find the earliest position
 * at which an arm ending at the end of the subject can start, the
 * floor, and to try nothing between the first position and that.
 *
 * Every top-level arm must be one of two kinds. A head arm opens with
 * \A. A tail arm ends with \z, \Z or a $ outside /m, and everything
 * before that anchor has a bounded width, except that the item next to
 * the anchor can repeat a class or exact character without limit. One
 * test is recorded, so only one arm can have such a run. The bound kept for
 * the text before the run is the largest of any tail arm, counting the
 * whole of an arm without a run. A run never reaches past the anchor,
 * so that one bound is safe for every arm. */
static void
S_iirex_plan_tail(pTHX_ struct iirex_tree *tree, const iirex_position *pos)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_TAIL;

    iirex_node * const *nodes = tree->nodes;
    U32 run = 0;
    SSize_t back = 0;
    U8 flags = 0;

    for (U32 arm = 1; arm < tree->count; arm = nodes[arm]->after) {
        const iirex_node *sequence = nodes[arm];
        if (sequence->kind != NU_SEQUENCE || sequence->parent
            || sequence->repeat_min != 1 || sequence->repeat_max != 1
            || arm + 1 >= sequence->after)
            return;

        const iirex_node *first = nodes[arm + 1];
        if (first->kind == NU_ANCHOR && first->op == SBOL && first->repeat_min) {
            flags |= REG_TAIL_HEAD;
            continue;
        }

        U32 last = arm + 1, before = 0;
        while (nodes[last]->after < sequence->after) {
            before = last;
            last = nodes[last]->after;
        }
        const iirex_node *end = nodes[last];
        if (end->kind != NU_ANCHOR || !end->repeat_min
            || (end->op != EOS && end->op != SEOL))
            return;
        if (end->op == SEOL)
            flags |= REG_TAIL_SEOL;

        /* A property that is defined at run time is looked up when its
         * class first tests a character, and the match dies if it does
         * not exist. The floor would test a run of it before any arm
         * is tried, and for one in the text before the run it would
         * skip the starts from which the matcher gets that far. The
         * same goes for a class that warns when it is tested against
         * a code point above Unicode. */
        for (U32 i = arm + 1; i < sequence->after; i++) {
            if (nodes[i]->kind != NU_SET)
                continue;
            const resolved_regclass *set = &tree->classes[IIREX_SET_ID(nodes[i])];
            if (set->runtime_defns
                || (!set->depends && (set->flags & ANYOF_WARN_SUPER__shared)))
                return;
        }

        SSize_t width = pos[last].offset.max;

        /* A run that is the last thing inside a group taken once, as
         * in /(\s+)$/ or /x(?:y\d+)$/, ends where the group ends. */
        while (before && nodes[before]->repeat_min == 1 && nodes[before]->repeat_max == 1
               && (nodes[before]->kind == NU_CAPTURE || nodes[before]->kind == NU_CHOICE)
               && before + 1 < nodes[before]->after)
        {
            const U32 group = before;
            U32 inner = group + 1;
            if (nodes[inner]->after != nodes[group]->after)
                break;              /* More than one arm */
            if (nodes[inner]->kind == NU_SEQUENCE) {
                if (nodes[inner]->repeat_min != 1 || nodes[inner]->repeat_max != 1
                    || inner + 1 >= nodes[inner]->after)
                    break;
                inner++;
                while (nodes[inner]->after < nodes[group]->after)
                    inner = nodes[inner]->after;
            }
            before = inner;
        }
        if (before && nodes[before]->repeat_max == REG_INFTY
            && nodes[before]->after == before + 1
            && (nodes[before]->kind == NU_SET || nodes[before]->kind == NU_POSIX
                || (nodes[before]->kind == NU_LITERAL
                    && iirex_exact_character(tree, nodes[before]))))
        {
            if (run)
                return;
            run = before;
            width = pos[before].offset.max;
        }
        if (width > U16_MAX)
            return;
        back = MAX(back, width);
        flags |= REG_TAIL_ARM;
    }

    if (!(flags & REG_TAIL_ARM))
        return;

    /* A greedy whitespace or digit run followed only by the end anchor
     * can finish the match without a forward pass. The two-arm case
     * targets trimming with the same run at both ends. Both arms have
     * minimum one, so the pattern's minimum gives the tail's minimum. */
    if (run && nodes[run]->kind == NU_POSIX) {
        const iirex_node * const node = nodes[run];
        const U32 tail = node->parent;
        const bool bare_tail = run == tail + 1 && nodes[tail]->after == run + 2
                            && nodes[tail]->after == tree->count;
        bool complete = bare_tail && tail == 1;
        if (bare_tail && tail == 4 && nodes[1]->after == tail
            && (flags & REG_TAIL_HEAD) && node->repeat_min == 1)
        {
            const iirex_node * const head = nodes[3];
            complete = head->parent == 1 && head->kind == NU_POSIX
                    && head->op == node->op
                    && IIREX_POSIX_ID(head) == IIREX_POSIX_ID(node)
                    && head->repeat_min == 1 && head->repeat_max == REG_INFTY
                    && head->quantifier_mode == NU_GREEDY;
        }
        if (complete && node->repeat_min && node->quantifier_mode == NU_GREEDY
            && (node->op == POSIXA || node->op == POSIXD || node->op == POSIXU)
            && (IIREX_POSIX_ID(node) == CC_ENUM_SPACE_
                || IIREX_POSIX_ID(node) == CC_ENUM_DIGIT_))
            flags |= REG_TAIL_COMPLETE;
    }

    tree->search.tail_row = NULL;
    tree->search.tail_class = run;
    tree->search.tail_back = (U16)back;
    tree->search.tail_flags = flags;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    DEBUG_OPTIMISE_r(re_printf("  tail floor: run #%u, %u before it%s\n",
                               (unsigned)run, (unsigned)back,
                               flags & REG_TAIL_HEAD ? ", head arm" : ""));
}

/* What a part of a tail arm looks like from outside, while its
 * positions are laid out in a row: the positions that can take its
 * first character and its last, and whether it can match nothing. */
struct iirex_row_part {
    UV first, last;
    bool nullable;
};

/* Put b after a. Every position that can begin b can follow every one
 * that can end a. */
PERL_STATIC_INLINE void
S_iirex_row_append(struct reg_tail_row *row, iirex_row_part *a,
                   const iirex_row_part *b)
{
    for (U8 i = 0; i < row->count; i++) {
        if (b->first & ((UV)1 << i))
            row->item[i].pred |= a->last;
    }

    const UV first = a->first | (a->nullable ? b->first : 0);
    a->last = b->last | (b->nullable ? a->last : 0);
    a->first = first;
    a->nullable = a->nullable && b->nullable;
}

/* Lay out the node at id as positions in the row, and describe it in
 * part. Returns false for anything the row cannot stand for.
 *
 * The row may accept more than the node does, never less, since its
 * only use is a floor and a floor that is too early costs time, where
 * one that is too late loses a match. So a count is kept only as "can
 * be absent" and "can repeat", and a lazy or possessive quantifier is
 * read as a greedy one. What is left out is whatever can be seen to
 * run, or can match text that the row has no position for. */
static bool
S_iirex_row_part(pTHX_ const struct iirex_tree *tree, U32 id,
                 struct reg_tail_row *row, U32 *row_nodes,
                 iirex_row_part *part)
{
    PERL_ARGS_ASSERT_IIREX_ROW_PART;

    iirex_node * const *nodes = tree->nodes;
    const iirex_node *node = nodes[id];

    part->first = part->last = 0;
    part->nullable = false;

    switch (node->kind) {
    case NU_LITERAL: {
        if (node->op != EXACT)
            return false;

        const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(node);
        const U8 * const end = text + IIREX_LITERAL(node).match_length;

        /* A count belongs to one character. */
        if ((node->repeat_min != 1 || node->repeat_max != 1)
            && !iirex_exact_character(tree, node))
            return false;

        if (text == end)
            part->nullable = true;

        while (text < end) {
            STRLEN skip = 1;
            const UV codepoint = tree->utf8
                               ? utf8_to_uvchr_buf(text, end, &skip) : *text;
            if (row->count >= REG_ROW_MAX || !skip)
                return false;

            const U8 i = row->count++;
            row->item[i].codepoint = codepoint;
            row->item[i].test = 0;
            row->item[i].pred = part->last;
            row_nodes[i] = 0;
            if (!part->first)
                part->first = (UV)1 << i;
            part->last = (UV)1 << i;
            text += skip;
        }
        break;
    }

    case NU_SET: {
        /* A property defined at run time is looked up, and can die,
         * when its class first tests a character, and some classes
         * warn when they test a code point above Unicode. A class
         * with a fold of several characters matches text the row has
         * no positions for. */
        const resolved_regclass *set = &tree->classes[IIREX_SET_ID(node)];
        if (set->runtime_defns || set->multi_matches || set->locale
            || set->locale_only || set->posixl
            || (!set->depends && (set->flags & ANYOF_WARN_SUPER__shared)))
            return false;
    }
        /* FALLTHROUGH */
    case NU_POSIX:
    case NU_CLASS: {
        if (node->after != id + 1 || row->count >= REG_ROW_MAX)
            return false;

        /* A run of any character reaches back to the start of the
         * line, so the floor would be found there after reading the
         * whole line, and save nothing. */
        if (node->kind == NU_CLASS && node->repeat_max == REG_INFTY)
            return false;

        const U8 i = row->count++;
        row->item[i].codepoint = 0;
        row->item[i].test = 0;      /* Known once the class is emitted */
        row->item[i].pred = 0;
        row_nodes[i] = id;
        part->first = part->last = (UV)1 << i;
        break;
    }

    case NU_SEQUENCE:
        part->nullable = true;
        for (U32 child = id + 1; child < node->after; child = nodes[child]->after) {
            iirex_row_part next;
            if (!S_iirex_row_part(aTHX_ tree, child, row, row_nodes, &next))
                return false;
            S_iirex_row_append(row, part, &next);
        }
        break;

    case NU_CHOICE:
    case NU_CAPTURE:
        if (node->after == id + 1)
            part->nullable = true;
        for (U32 arm = id + 1; arm < node->after; arm = nodes[arm]->after) {
            iirex_row_part next;
            if (!S_iirex_row_part(aTHX_ tree, arm, row, row_nodes, &next))
                return false;
            part->first |= next.first;
            part->last |= next.last;
            part->nullable = part->nullable || next.nullable;
        }
        break;

    default:
        return false;
    }

    if (!node->repeat_max)
        return false;

    /* Around again: what begins the part can follow what ends it. */
    if (node->repeat_max > 1) {
        for (U8 i = 0; i < row->count; i++) {
            if (part->first & ((UV)1 << i))
                row->item[i].pred |= part->last;
        }
    }
    if (!node->repeat_min)
        part->nullable = true;

    return true;
}

/* Plan a tail floor for arms that S_iirex_plan_tail() cannot measure:
 * ones with more than one run, as in /\d+\.\d+$/ or /\w+\s*$/, with an
 * optional group, as in /([\w:]+::)?(\w+)$/, or with a choice. Every
 * top-level arm must still open with \A or end at the end of the
 * subject. The tail arms, without their anchors, become one row of
 * positions. The matcher reads the subject backwards through the row
 * to find the first position from which an arm reaches the end. */
static void
S_iirex_plan_tail_row(pTHX_ struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_TAIL_ROW;

    iirex_node * const *nodes = tree->nodes;
    U8 flags = 0;

    /* Most patterns have an arm that is neither kind. See that before
     * making room for a row. */
    for (U32 arm = 1; arm < tree->count; arm = nodes[arm]->after) {
        const iirex_node *sequence = nodes[arm];
        if (sequence->kind != NU_SEQUENCE || sequence->parent
            || arm + 1 >= sequence->after)
            return;

        const iirex_node *first = nodes[arm + 1];
        const iirex_node *end = sequence->last_child;
        if (!(first->kind == NU_ANCHOR && first->op == SBOL)
            && !(end && end->kind == NU_ANCHOR
                 && (end->op == EOS || end->op == SEOL)))
            return;
    }

    /* The compiler's mortals own the plan until the program is
     * installed, which copies what it uses. */
    SV * const buffer = sv_2mortal(newSV(REG_ROW_SIZE(REG_ROW_MAX)
                                         + REG_ROW_MAX * sizeof(U32)));
    struct reg_tail_row * const row = (struct reg_tail_row *)SvPVX(buffer);
    U32 * const row_nodes = (U32 *)((char *)row + REG_ROW_SIZE(REG_ROW_MAX));
    Zero(row, REG_ROW_SIZE(REG_ROW_MAX), char);

    for (U32 arm = 1; arm < tree->count; arm = nodes[arm]->after) {
        const iirex_node *sequence = nodes[arm];
        if (sequence->kind != NU_SEQUENCE || sequence->parent
            || sequence->repeat_min != 1 || sequence->repeat_max != 1
            || arm + 1 >= sequence->after)
            return;

        const iirex_node *first = nodes[arm + 1];
        if (first->kind == NU_ANCHOR && first->op == SBOL && first->repeat_min) {
            flags |= REG_TAIL_HEAD;
            continue;
        }

        U32 last = arm + 1;
        while (nodes[last]->after < sequence->after)
            last = nodes[last]->after;

        const iirex_node *end = nodes[last];
        if (end->kind != NU_ANCHOR || !end->repeat_min
            || (end->op != EOS && end->op != SEOL))
            return;
        const U8 which = end->op == SEOL ? REG_ROW_SEOL : REG_ROW_EOS;

        iirex_row_part whole = { 0, 0, true };
        for (U32 child = arm + 1; child < last; child = nodes[child]->after) {
            iirex_row_part next;
            if (!S_iirex_row_part(aTHX_ tree, child, row, row_nodes, &next))
                return;
            S_iirex_row_append(row, &whole, &next);
        }

        row->first |= whole.first;
        row->last[which] |= whole.last;
        if (whole.nullable)
            row->empty |= 1 << which;
        flags |= REG_TAIL_ARM;
        if (which == REG_ROW_SEOL)
            flags |= REG_TAIL_SEOL;
    }

    if (!(flags & REG_TAIL_ARM) || !row->count)
        return;

    tree->search.tail_row = row;
    tree->search.tail_row_nodes = row_nodes;
    tree->search.tail_class = 0;
    tree->search.tail_back = 0;
    tree->search.tail_flags = flags;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    DEBUG_OPTIMISE_r(re_printf("  tail floor: row of %u positions%s\n",
                               (unsigned)row->count,
                               flags & REG_TAIL_HEAD ? ", head arm" : ""));
}

/* Tail checks.
 *
 * A tail marks a word that stands immediately before an end anchor.
 * The executor then looks for the word where such an anchor can match:
 * at the end of the subject, before a final newline for $ and \Z, or
 * at any line end when the pattern as a whole is /m. That narrows the
 * search far more than a word that can be anywhere. There are three
 * cases. The word occurs once: iirex_mark_tails() flags it and the
 * literal chooser carries the flag into the check. The pattern has an
 * end anchor but no word before it: iirex_plan_end() records an empty
 * tail. The word is the body of a repeat, where only the last copy
 * meets the anchor and the first copy says nothing about the end:
 * iirex_promote_group_tail() moves the check to that last copy. */

/* The executor's tail check follows the flags of the whole pattern. With
 * /m it accepts any line end, which is also sound for a single-line
 * anchor. Without /m it accepts only the subject end, so a scoped
 * multiline anchor as in (?m:$) cannot use it. */
#define IIREX_END_ANCHOR(node, multiline)                               \
    ((node)->kind == NU_ANCHOR                                          \
     && ((node)->op == SEOL || (node)->op == EOS                        \
         || ((node)->op == MEOL && (multiline))))

/* Compile with -DIIREX_OPTIMIZE_GROUP_TAIL=0 to look for the end anchor
 * only in the literal's own sequence. */
#ifndef IIREX_OPTIMIZE_GROUP_TAIL
#  define IIREX_OPTIMIZE_GROUP_TAIL 1
#endif

/* A literal immediately before an end anchor must end at the subject
 * end or before its final newline, or under /m at any line end.
 * Ordinary code blocks consume nothing. Stay within one sequence and
 * keep the first iteration of a repeated literal distinct from the
 * last. */
static void
S_iirex_mark_tails(const struct iirex_tree *tree, iirex_position *pos,
                   bool multiline)
{
    PERL_ARGS_ASSERT_IIREX_MARK_TAILS;

    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (!pos[i].required || node->kind != NU_LITERAL || !node->repeat_min)
            continue;
        /* The anchor may follow the group that the literal ends, as
         * in (a(b))$. Climb out of groups that have a single arm and
         * match at least once, so the literal is still the last text
         * before the anchor on the only path. When such a group can
         * repeat, as in (?:ab)+$, that holds for its last copy only. */
        bool repeated = node->repeat_max != 1;
        bool unbounded = node->repeat_max == REG_INFTY;
        for (U32 cur = i; cur; ) {
            const iirex_node *up = tree->nodes[tree->nodes[cur]->parent];
            const U32 end = up->after;
            U32 next = tree->nodes[cur]->after;
            while (next < end && tree->nodes[next]->kind == NU_EVAL
                   && IIREX_EVAL(tree->nodes[next]).mode != NU_DYNAMIC_EVAL)
                next = tree->nodes[next]->after;
            if (next < end) {
                /* The anchor may equally open the next group, as in
                 * a($). */
                while (IIREX_OPTIMIZE_GROUP_TAIL && pos[next].required
                       && next + 1 < tree->nodes[next]->after
                       && tree->nodes[next]->repeat_min == 1
                       && tree->nodes[next]->repeat_max == 1
                       && (tree->nodes[next]->kind == NU_SEQUENCE
                           || ((tree->nodes[next]->kind == NU_CAPTURE
                                || tree->nodes[next]->kind == NU_ATOMIC
                                || tree->nodes[next]->kind == NU_CHOICE)
                               && tree->nodes[next + 1]->after
                                  == tree->nodes[next]->after)))
                    next++;
                if (pos[next].required
                    && IIREX_END_ANCHOR(tree->nodes[next], multiline))
                {
                    if (!repeated)
                        pos[i].tail = TRUE;
                    pos[i].unbounded_tail = unbounded;
                    /* The same holds for the last copy of each group
                     * that the literal ends. */
                    for (U32 n = i; ; n = tree->nodes[n]->parent) {
                        pos[n].last_tail = TRUE;
                        pos[n].tail_anchor = next;
                        if (n == cur)
                            break;
                    }
                }
                break;
            }
            const U32 first = tree->nodes[cur]->parent + 1;
            if (!IIREX_OPTIMIZE_GROUP_TAIL || !up->repeat_min
                || (up->kind != NU_SEQUENCE && up->kind != NU_CAPTURE
                    && up->kind != NU_ATOMIC && up->kind != NU_CHOICE)
                || (up->kind != NU_SEQUENCE
                    && tree->nodes[first]->after != up->after))
                break;
            if (up->repeat_max != 1)
                repeated = TRUE;
            if (up->repeat_max == REG_INFTY)
                unbounded = TRUE;
            cur = tree->nodes[cur]->parent;
        }
    }
}

/* The slot for a word found at this range of offsets. */
#define IIREX_CHECK_SLOT(offset)                                        \
    ((offset).min != (offset).max ? NU_CHECK_FLOATING : NU_CHECK_FIXED)

/* A lookbehind-local ACCEPT cannot bypass text outside the lookbehind.
 * To recover that text, check the prefix from the beginning. An attempt
 * without the required text can still resolve a runtime property inside
 * the lookbehind. Walk only tests that have no such effects, and leave the
 * ordinary cutoff in place for the rest of the planner. */
static U32
S_iirex_literal_prefix(const struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_LITERAL_PREFIX;

    const U32 prefix = tree->search.prefix_end;
    if (prefix == tree->count)
        return prefix;
    const iirex_node *first = tree->nodes[prefix];
    if (first->kind != NU_VERB || IIREX_VERB(first) != NU_ACCEPT || IIREX_LABEL(first))
        return prefix;

    U32 behind = 0;
    U32 i;
    for (i = 1; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        switch (node->kind) {
            case NU_SEQUENCE:
            case NU_CHOICE:
            case NU_CAPTURE:
                continue;
            case NU_ASSERTION:
                if (iirex_is_lookbehind(node)) {
                    behind = MAX(behind, node->after);
                    continue;
                }
                break;
            case NU_LITERAL:
                if (node->op == EXACT)
                    continue;
                break;
            case NU_BACKREF:
                if (node->op == REF)
                    continue;
                break;
            case NU_BOUNDARY:
                if (node->op == BOUND && IIREX_BOUNDARY(node) == TRADITIONAL_BOUND)
                    continue;
                break;
            case NU_VERB:
                if (i < behind && IIREX_VERB(node) == NU_ACCEPT && !IIREX_LABEL(node))
                    continue;
                break;
            default:
                break;
        }
        break;
    }
    return MAX(prefix, i);
}

/* Offer a text for one of the checks. It takes the place of a shorter one. A
 * floating text that loses, or that loses its place, can still be the spare
 * one, unless the floating text implies it. Return where the text is now, or
 * NULL. A caller that builds texts in one buffer has to copy it then. */
static iirex_literal_check *
S_iirex_offer_check(pTHX_ const struct iirex_tree *tree, iirex_literal_check *checks,
                    const iirex_literal_check *offered, enum iirex_check_tie tie)
{
    PERL_ARGS_ASSERT_IIREX_OFFER_CHECK;

    if (!offered->chars)
        return NULL;
    iirex_literal_check * const spare = &checks[NU_CHECK_SPARE];
    iirex_literal_check *place = &checks[IIREX_CHECK_SLOT(offered->offset)];
    const bool floating = place != &checks[NU_CHECK_FIXED];
    for (;;) {
        if (offered->chars > place->chars
            || (offered->chars == place->chars
                && (tie == NU_TIE_TAIL ? offered->tail && !place->tail
                    : tie == NU_TIE_EARLIER && offered->offset.min < place->offset.min)))
            break;
        if (!floating || place == spare || iirex_check_implies(tree, place, offered))
            return NULL;
        place = spare;
    }
    if (floating && place != spare && place->chars
        && !iirex_check_implies(tree, offered, place))
        *spare = *place;
    *place = *offered;
    return place;
}

/* The fewest characters that a text at 'offset' must exceed to be of use */
static SSize_t
S_iirex_least_check(const iirex_literal_check *checks, iirex_width offset)
{
    PERL_ARGS_ASSERT_IIREX_LEAST_CHECK;

    return checks[IIREX_CHECK_SLOT(offset) == NU_CHECK_FIXED
                  ? NU_CHECK_FIXED : NU_CHECK_SPARE].chars;
}

/* Seed the checks from contiguous slices of the literal pool that the
 * nodes from 'first' up to 'end' have.
 * Equal offset bounds select the fixed check. A range selects the
 * floating check. Use bytes to find adjacent
 * slices in the pool and characters to compare their lengths.
 * At equal length prefer a span that reaches an end anchor. */
static void
S_iirex_choose_literals(pTHX_ const struct iirex_tree *tree,
                        const iirex_position *pos,
                        const iirex_width_entry *widths,
                        U32 first, U32 end, iirex_literal_check *checks)
{
    PERL_ARGS_ASSERT_IIREX_CHOOSE_LITERALS;

    /* The search string may span a zero-width code block. Keep the
     * emitted literals separate so the block still runs at its original
     * position when the search succeeds. */
    iirex_literal_check span = { 0 };
    for (U32 i = first; i < end; i++) {
        const iirex_node *node = tree->nodes[i];
        /* A group boundary does not interrupt a required substring.
         * Its captures still need to run in the emitted program. */
        if (pos[i].required && !node->quantified
            && (node->kind == NU_SEQUENCE || node->kind == NU_CHOICE
                || node->kind == NU_CAPTURE || node->kind == NU_RESET
                || (node->kind == NU_EVAL && IIREX_EVAL(node).mode != NU_DYNAMIC_EVAL)))
            continue;
        /* EXACTL compares the same text as EXACT. Keep the emitted
         * instruction for its runtime locale checks. */
        if (!pos[i].required || node->kind != NU_LITERAL
            || (!IS_EXACT_OR_NF(node->op) && node->op != EXACTL))
        {
            iirex_offer_check(tree, checks, &span, NU_TIE_TAIL);
            Zero(&span, 1, iirex_literal_check);
            continue;
        }
        if (!span.id || node->quantified
            || pos[span.id].repeat_end != pos[i].repeat_end
            || IIREX_OFFSET(tree->nodes[span.id]) + span.bytes != IIREX_OFFSET(node))
        {
            if (!IIREX_LITERAL(node).match_length)
                continue;
            iirex_offer_check(tree, checks, &span, NU_TIE_TAIL);
            span.id = i;
            span.offset = pos[i].offset;
            span.chars = span.bytes = 0;
        }
        span.bytes += IIREX_LITERAL(node).match_length;
        span.chars += widths[i].body.min;
        span.tail = pos[i].tail;
        if (node->quantified) {
            iirex_offer_check(tree, checks, &span, NU_TIE_TAIL);
            Zero(&span, 1, iirex_literal_check);
        }
    }
    iirex_offer_check(tree, checks, &span, NU_TIE_TAIL);
}

/* Keep the executor's word intact while searching for its non-folding parts.
 * In /ss---abc/iu the hyphens start one or two characters into the word,
 * depending on whether the first two letters match a sharp s. */
static void
S_iirex_fold_checks(pTHX_ struct iirex_tree *tree, const iirex_position *pos,
                    U32 first, U32 end_node, iirex_literal_check *checks)
{
    PERL_ARGS_ASSERT_IIREX_FOLD_CHECKS;

    for (U32 i = first; i < end_node; i++) {
        const iirex_node *word = tree->nodes[i];
        if (!pos[i].required || word->kind != NU_LITERAL || !IIREX_LITERAL(word).match_length
            || (word->op == EXACTFS
                ? word->fold_charset == REGEX_LOCALE_CHARSET
                : !isEXACTFish(word->op) || word->op == EXACTFL
                  || word->op == EXACTFLU8))
            continue;

        const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(word);
        const U8 *end = text + IIREX_LITERAL(word).match_length;
        const U8 *p = text;
        iirex_width offset = pos[i].offset;
        while (p < end) {
            const U8 *fold = p;
            while (p < end && iirex_in_fold(tree, p, end))
                p += tree->utf8 ? UTF8SKIP(p) : 1;
            if (p == end)
                break;
            if (p != fold) {
                iirex_node part = *word;
                IIREX_OFFSET(&part) += fold - text;
                IIREX_LITERAL(&part).match_length = p - fold;
                const iirex_width width = iirex_literal_width(tree, &part);
                offset.min += MIN(width.min, OPTIMIZE_INFTY - offset.min);
                offset.max += MIN(width.max, OPTIMIZE_INFTY - offset.max);
            }
            const U8 *start = p;
            SSize_t chars = 0;
            do {
                p += tree->utf8 ? UTF8SKIP(p) : 1;
                chars++;
            } while (p < end && !iirex_in_fold(tree, p, end));

            iirex_literal_check check = { 0 };
            check.id = i;
            check.skip = start - text;
            check.bytes = p - start;
            check.chars = chars;
            check.offset = offset;
            check.tail = p == end && pos[i].tail;
            iirex_offer_check(tree, checks, &check, NU_TIE_FIRST);
            offset.min += MIN(chars, OPTIMIZE_INFTY - offset.min);
            offset.max += MIN(chars, OPTIMIZE_INFTY - offset.max);
        }
    }
}

/* Require text behind a block that returns a pattern, from the node 'first' on.
 *
 * Whatever the block returns, every match needs that text. But what it returns
 * can have a (*COMMIT), and a start that would get to it must not be left out
 * for a later start that then matches. So the text may only end the search.
 * It does that if it has no greatest offset. If it is missing for one start,
 * it is missing for all later ones too. In (?=(??{ f() })c)c the 'c' has a
 * fixed place, and to look for it there would pass over the 'x' in "xc", so
 * it has to be given up. The least length ends the search in the same way. */
static void
S_iirex_text_behind_block(pTHX_ struct iirex_tree *tree, const iirex_position *pos,
                          const iirex_width_entry *widths, U32 first, U32 end, bool joined)
{
    PERL_ARGS_ASSERT_IIREX_TEXT_BEHIND_BLOCK;

    iirex_literal_check texts[NU_CHECK_TEXTS];
    Zero(texts, NU_CHECK_TEXTS, iirex_literal_check);
    iirex_choose_literals(tree, pos, widths, first, end, texts);
    if (tree->features.folds || tree->features.simple_folds)
        iirex_fold_checks(tree, pos, first, end, texts);
    if (joined && end == tree->count) {
        /* Join a repeat and what follows it, as in a+x. The walk goes by the
         * sequences, also by those around the block. What is in front of the
         * block is not offered, nor is a group around it, as its first text
         * can be in front. */
        iirex_position *behind;
        iirex_literal_check front[NU_CHECK_TEXTS];
        Newx(behind, tree->count, iirex_position);
        SAVEFREEPV(behind);
        Copy(pos, behind, tree->count, iirex_position);
        for (U32 i = 0; i < first; i++)
            if (tree->nodes[i]->kind != NU_SEQUENCE || tree->nodes[i]->after <= first)
                behind[i].required = false;
        Copy(tree->search.checks, front, NU_CHECK_TEXTS, iirex_literal_check);
        Copy(texts, tree->search.checks, NU_CHECK_TEXTS, iirex_literal_check);
        iirex_word_runs(tree, behind, widths, false);
        Copy(tree->search.checks, texts, NU_CHECK_TEXTS, iirex_literal_check);
        Copy(front, tree->search.checks, NU_CHECK_TEXTS, iirex_literal_check);
    }

    for (unsigned i = 0; i < NU_CHECK_TEXTS; i++) {
        texts[i].offset.max = OPTIMIZE_INFTY;
        iirex_offer_check(tree, tree->search.checks, &texts[i], NU_TIE_TAIL);
    }
    tree->search.behind_block = first;
}

/* What there is to know about a group that is called. The entry for the whole
 * pattern stands for what it takes from its calls alone. */
typedef struct {
    iirex_literal_check texts[NU_CHECK_TEXTS];  /* The longest that every way
                                 * through it has, with their offsets in it */
    U32 node;
    U32 uses;                   /* What it runs in every way, and that is
                                 * not done yet */
    U32 used_by;                /* The first node that runs it so, or zero */
} iirex_called_group;

/* Require text that stands in a called group. In \A(?:a|aa)*(?&q) with the
 * rule (?<q>[^z]c) every match has a 'c', and to know that saves all the ways
 * through the loop if there is none.
 *
 * A text counts if every way through the pattern makes the call and every way
 * through the group has the text. Each group is scanned once, up to the first
 * node that can have an effect. That can be an (*ACCEPT), which leaves the
 * group, or a verb or a block that has to run even if the text is missing. A
 * called group that stands in another one is not scanned with it, but taken
 * like a call at that place. Then the groups hand their longest text back to
 * where they are run, beginning with those that need no other. So the time
 * depends on the number of nodes, not on the number of ways to a group.
 *
 * Nothing is counted for a call that leads back to itself.
 *
 * 'end' is where the text of the pattern itself stops being required. A call
 * that can die, by a recursion without progress or a property that is not
 * defined, is not before it. */
static void
S_iirex_called_text(pTHX_ struct iirex_tree *tree, const iirex_width_entry *widths,
                    const bool *effects, U32 end)
{
    PERL_ARGS_ASSERT_IIREX_CALLED_TEXT;

    iirex_node * const *nodes = tree->nodes;
    const U32 count = tree->count;
    iirex_called_group *groups;
    U32 *number;                /* Of the group at a node, or zero */
    U32 *next_use;              /* The next node that runs the same group */
    U32 *user;                  /* The group that a node belongs to */
    U32 *ready;
    U32 *cycle;
    U8 *skipped;
    iirex_position *inside;     /* From the start of the group that it is in */
    U32 used = 0, readied = 0;

    ENTER;
    Newxz(number, count, U32);
    SAVEFREEPV(number);
    Newxz(skipped, count, U8);
    SAVEFREEPV(skipped);
    number[0] = ++used;
    for (U32 i = 1; i < count; i++) {
        skipped[i] = IIREX_ONLY_CALLED(nodes[i]);
        if (nodes[i]->kind == NU_CALL) {
            const U32 body = iirex_call_body(tree, nodes[i]);
            if (!number[body])
                number[body] = ++used;
        }
    }
    Newxz(groups, used + 1, iirex_called_group);
    SAVEFREEPV(groups);
    Newx(ready, used, U32);
    SAVEFREEPV(ready);
    Newx(next_use, count, U32);
    SAVEFREEPV(next_use);
    Newx(user, count, U32);
    SAVEFREEPV(user);
    Newxz(inside, count, iirex_position);
    SAVEFREEPV(inside);
    Newxz(cycle, count, U32);
    SAVEFREEPV(cycle);
    iirex_call_cycles(tree, skipped, cycle);

    iirex_positions(tree, widths, number, inside);
    for (U32 i = 0; i < count; i++)
        if (number[i])
            groups[number[i]].node = i;

    for (U32 g = 1; g <= used; g++) {
        iirex_called_group *group = &groups[g];
        const U32 last = group->node ? nodes[group->node]->after : end;
        U32 first = group->node + 1;
        while (first < last) {
            U32 i = first;
            while (i < last && i != end && !skipped[i] && !number[i]
                   && nodes[i]->kind != NU_CALL && !S_iirex_search_effect(tree, nodes[i]))
                i++;
            /* iirex_plan_search() has looked at the text of the pattern
             * itself. */
            if (group->node) {
                iirex_choose_literals(tree, inside, widths, first, i, group->texts);
                if (tree->features.folds || tree->features.simple_folds)
                    iirex_fold_checks(tree, inside, first, i, group->texts);
            }
            if (i == last || i == end)
                break;
            if (!skipped[i]) {
                const bool call = nodes[i]->kind == NU_CALL;
                if (!call && !number[i])
                    break;
                const U32 body = call ? iirex_call_body(tree, nodes[i]) : i;
                if (inside[i].required && !(call && cycle[i] == cycle[body])) {
                    iirex_called_group *run = &groups[number[body]];
                    next_use[i] = run->used_by;
                    run->used_by = i;
                    user[i] = g;
                    group->uses++;
                }
                if (effects[body] || (i < end && nodes[i]->after > end))
                    break;
            }
            first = nodes[i]->after;
        }
        if (!group->uses)
            ready[readied++] = g;
    }

    while (readied) {
        const iirex_called_group *run = &groups[ready[--readied]];
        for (U32 i = run->used_by; i; i = next_use[i]) {
            iirex_called_group *group = &groups[user[i]];
            for (unsigned t = 0; t < NU_CHECK_TEXTS; t++) {
                iirex_literal_check text = run->texts[t];
                const iirex_width start = inside[i].offset;
                text.offset.min += MIN(start.min, OPTIMIZE_INFTY - text.offset.min);
                text.offset.max += MIN(start.max, OPTIMIZE_INFTY - text.offset.max);
                iirex_offer_check(tree, group->texts, &text, NU_TIE_EARLIER);
            }
            if (!--group->uses)
                ready[readied++] = user[i];
        }
    }

    const iirex_literal_check *texts = groups[1].texts;
    iirex_literal_check *fixed = &tree->search.checks[NU_CHECK_FIXED];
    iirex_literal_check *floating = &tree->search.checks[NU_CHECK_FLOATING];
    iirex_offer_check(tree, tree->search.checks, &texts[NU_CHECK_FLOATING], NU_TIE_FIRST);
    iirex_offer_check(tree, tree->search.checks, &texts[NU_CHECK_SPARE], NU_TIE_FIRST);
    /* With an anchor at the start, re_intuit_start() does not look for the
     * floating text if there is a fixed one. In \A(?&q)(?:(a)|aa)*(?:x\1|y)c
     * that would hide a missing 'c' behind a fixed text of the call, which
     * an attempt tests before the loop anyway. So leave that text out if a
     * floating one is there and iirex_install_search() has room for it. */
    const bool one_start = (tree->search.anchors & PREGf_ANCH)
                        && !(tree->search.anchors & PREGf_ANCH_MBOL);
    const bool searched = floating->chars && iirex_check_fits(tree, floating);
    if (texts[NU_CHECK_FIXED].chars > fixed->chars
        && !(one_start && searched && !fixed->chars))
        *fixed = texts[NU_CHECK_FIXED];
    LEAVE;
}

/* Without a required literal, the end anchor still bounds the search.
 * The executor represents this as an empty string with a tail check, fixed
 * when the anchor has one offset and floating otherwise. For \z the executor
 * must still rule out a final newline after the check succeeds. */
static void
S_iirex_plan_end(const struct iirex_tree *tree, const iirex_position *pos,
                 iirex_literal_check *checks, bool multiline)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_END;

    if (checks[NU_CHECK_FIXED].id || checks[NU_CHECK_FLOATING].id)
        return;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (IIREX_END_ANCHOR(node, multiline) && pos[i].required)
        {
            const iirex_width offset = pos[i].offset;
            iirex_literal_check *check
                = &checks[offset.max == OPTIMIZE_INFTY
                          ? NU_CHECK_FLOATING : IIREX_CHECK_SLOT(offset)];
            check->id = i;
            check->offset = offset;
            check->tail = TRUE;
            return;
        }
    }
}

/* Keep the arms in source order. The sequence nodes own their capture
 * bounds and continuations even when several words share a prefix. */
static iirex_alternatives
S_iirex_collect_alternatives(iirex_node * const *nodes, U32 id)
{
    PERL_ARGS_ASSERT_IIREX_COLLECT_ALTERNATIVES;

    iirex_alternatives group = { 0 };
    group.first = id + 1;
    group.after = nodes[id]->after;
    group.words_only = TRUE;
    group.all_prefixed = TRUE;
    for (U32 i = group.first; i < group.after; i = nodes[i]->after) {
        const U32 leaf = iirex_leaf_arm(nodes, i, group.after);
        if (leaf != i) {
            group.nested = TRUE;
            i = leaf;
        }
        const iirex_arm arm = iirex_arm_prefix(nodes, i);
        group.count++;
        if (i + 1 == nodes[i]->after) {
            group.has_empty = TRUE;
            continue;
        }
        if (arm.prefix)
            group.octets += IIREX_LITERAL(nodes[arm.prefix]).match_length;
        else
            group.all_prefixed = FALSE;
        if (!arm.prefix || arm.continuation != nodes[i]->after)
            group.words_only = FALSE;
    }
    return group;
}

/* Each trie has one folding policy. Examine the joined words so a fold
 * spanning adjacent source atoms still uses that policy. */
static U16
S_iirex_trie_type(const struct iirex_tree *tree, const iirex_alternatives *group)
{
    PERL_ARGS_ASSERT_IIREX_TRIE_TYPE;

    iirex_node * const *nodes = tree->nodes;
    U16 type = 0;
    for (U32 i = iirex_leaf_arm(nodes, group->first, group->after);
         i < group->after; i = iirex_next_arm(nodes, i, group->after, group->nested))
    {
        if (i + 1 == nodes[i]->after)
            continue;
        const iirex_node *word = tree->nodes[i + 1];
        const U16 family = iirex_trie_word_type(tree, word);
        if (!family)
            return 0;
        type = type ? TRIE_COMPATIBLE_TYPE(type, family) : family;
        if (!type)
            return 0;
    }
    return TRIE_FINAL_TYPE(type);
}

/* Distinct one-byte words have no second successful arm at the same
 * position. Duplicate words must retain their backtracking order. */
static SV *
S_iirex_word_set(pTHX_ const struct iirex_tree *tree,
                 const iirex_alternatives *group)
{
    PERL_ARGS_ASSERT_IIREX_WORD_SET;

    if (group->octets != group->count || group->count > NUM_ANYOF_CODE_POINTS)
        return NULL;
    iirex_node * const *nodes = tree->nodes;
    SV *set = sv_2mortal(new_invlist_(group->count));
    for (U32 i = iirex_leaf_arm(nodes, group->first, group->after);
         i < group->after; i = iirex_next_arm(nodes, i, group->after, group->nested))
    {
        const iirex_node *word = tree->nodes[i + 1];
        const U8 ch = UCHARAT(tree->literals + IIREX_OFFSET(word));
        if (invlist_contains_cp_(set, ch))
            return NULL;
        set = add_cp_to_invlist(set, ch);
    }
    /* A generic bitmap can cost more to scan than a trie. Prefer the
     * class only when the matcher can use a mask on invariant bytes. */
    struct regnode_1 mask;
    return optimize_invariant_class(set, (regnode *)&mask) == END ? NULL : set;
}

/* The trie builder can extract the entire common word as one EXACT.
 * Identical alternatives must still retry a failing continuation. */
static bool
S_iirex_identical_words(const struct iirex_tree *tree,
                        const iirex_alternatives *group, U16 type)
{
    PERL_ARGS_ASSERT_IIREX_IDENTICAL_WORDS;

    iirex_node * const *nodes = tree->nodes;
    const U32 arm = iirex_leaf_arm(nodes, group->first, group->after);
    const iirex_node *first = nodes[arm + 1];
    if (type && first->op != type)
        return false;
    for (U32 i = iirex_next_arm(nodes, arm, group->after, group->nested);
         i < group->after; i = iirex_next_arm(nodes, i, group->after, group->nested))
    {
        const iirex_node *word = nodes[i + 1];
        if ((type && word->op != type)
            || IIREX_LITERAL(word).match_length != IIREX_LITERAL(first).match_length
            || memNE(tree->literals + IIREX_OFFSET(first), tree->literals + IIREX_OFFSET(word),
                     IIREX_LITERAL(first).match_length))
            return FALSE;
    }
    return TRUE;
}

struct iirex_trie_key {
    const U8 *text;
    STRLEN length;
    bool fold;           /* The text is as written, so ignore its case */
};

static int
S_compare_trie_keys(const void *a, const void *b)
{
    const struct iirex_trie_key *x = (const struct iirex_trie_key *)a;
    const struct iirex_trie_key *y = (const struct iirex_trie_key *)b;
    const STRLEN shared = MIN(x->length, y->length);
    for (STRLEN i = 0; i < shared; i++) {
        const U8 p = x->fold ? toLOWER_L1(x->text[i]) : x->text[i];
        const U8 q = y->fold ? toLOWER_L1(y->text[i]) : y->text[i];
        if (p != q)
            return p < q ? -1 : 1;
    }
    return (x->length > y->length) - (x->length < y->length);
}

/* Whether the word of one arm is the start of a longer word of another.
 * Where the longer word is there, a trie accepts both and tries their arms
 * in turn. Branches do the same without first paying to walk the trie. The
 * same word twice does not count, since one repeated word is no reason to
 * enter each of the other arms. Empty arms are left out. 'count' is at least
 * the number of words. */
bool
Perl_iirex_has_prefix_word(const struct iirex_tree *tree, U32 first, U32 after,
                           bool nested, U32 count, U16 type)
{
    PERL_ARGS_ASSERT_IIREX_HAS_PREFIX_WORD;

    iirex_node * const *nodes = tree->nodes;
    struct iirex_trie_key *words;
    U32 used = 0;
    Newx(words, count, struct iirex_trie_key);
    for (U32 arm = first; arm < after; arm = iirex_next_arm(nodes, arm, after, nested)) {
        if (arm + 1 == nodes[arm]->after)
            continue;
        const iirex_node *word = nodes[arm + 1];
        assert(used < count);
        words[used].text = (const U8 *)tree->literals + IIREX_OFFSET(word);
        words[used].length = IIREX_LITERAL(word).match_length;
        words[used].fold = type != EXACT && !tree->utf8;
        used++;
    }

    /* Every word that sorts between a prefix and a longer word starts with
     * that prefix too, so it is enough to compare neighbors. */
    bool found = false;
    if (used > 1)
        qsort(words, used, sizeof(*words), S_compare_trie_keys);
    for (U32 i = 1; i < used && !found; i++) {
        struct iirex_trie_key start = words[i];
        if (start.length <= words[i - 1].length)
            continue;
        start.length = words[i - 1].length;
        found = S_compare_trie_keys(&words[i - 1], &start) == 0;
    }
    Safefree(words);
    return found;
}

/* Decide how to enter each arm before looking for text common to
 * the arms. The same description of the choice serves both passes.
 * Visit outer choices first so a plan incorporating a nested choice
 * can take responsibility for its arms before we reach them. */
static void
S_iirex_plan_alternatives(pTHX_ struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_ALTERNATIVES;

    SV *limit = NULL;
    for (U32 i = 0; i < tree->count; i++) {
        const U32 index = tree->analysis[i].alternatives;
        if (!index)
            continue;
        iirex_choice_plan *plan = &tree->choices[index];
        plan->group = iirex_collect_alternatives(tree->nodes, i);
        if (!plan->group.all_prefixed)
            continue;
        /* The same rule as for part of a choice. See
         * iirex_plan_partial_tries(). */
        if (plan->group.has_empty && !plan->group.words_only) {
            const U32 leaf = iirex_leaf_arm(tree->nodes, plan->group.first,
                                            plan->group.after);
            if (IIREX_PENDING_FOLD(tree) || plan->group.count < IIREX_JUMP_WORDS_MIN
                || leaf + 1 == tree->nodes[leaf]->after)
                continue;
        }
        /* Nested arms with continuations become arms of the outer
         * trie only when no control verb in the group can observe
         * which alternation a retry leaves. */
        if (plan->group.nested && !plan->group.words_only) {
            U32 j = i + 1;
            while (j < plan->group.after && tree->nodes[j]->kind != NU_VERB)
                j++;
            if (j < plan->group.after)
                continue;
        }
        /* Whole-pattern locale words that fold to the same value have
         * no continuation to retry. Keep one EXACTFLU8 so the start-class
         * scan performs the same locale check as the matching node. */
        if (!i && plan->group.words_only && !plan->group.nested
            && !plan->group.has_empty
            && iirex_identical_words(tree, &plan->group, EXACTFLU8))
        {
            plan->method = NU_SINGLE_WORD;
            plan->literal_type = EXACTFLU8;
            continue;
        }
        plan->literal_type = iirex_trie_type(tree, &plan->group);
        if (!plan->literal_type)
            continue;
        if (plan->group.has_empty && !plan->group.words_only
            && iirex_has_prefix_word(tree,
                   iirex_leaf_arm(tree->nodes, plan->group.first, plan->group.after),
                   plan->group.after, plan->group.nested,
                   plan->group.count, plan->literal_type))
            continue;
        if (IIREX_PENDING_FOLD(tree)) {
            /* A trie that does not read full folds needs a whole
             * character, but a path can pass its empty word inside a fold. */
            if (plan->group.has_empty && plan->literal_type != EXACTFU)
                continue;
            /* Flattening would lose the boundary of a written class that
             * became a nested choice. */
            U32 j = i + 1;
            while (j < plan->group.after
                   && !IIREX_FOLD_BRACKET_BARRIER(tree->nodes[j]))
                j++;
            if (plan->group.nested && j < plan->group.after)
                continue;
        }
        if (plan->group.words_only && !plan->group.has_empty) {
            if (iirex_identical_words(tree, &plan->group, 0))
                continue;
            if (plan->literal_type == EXACT)
                plan->set = iirex_word_set(tree, &plan->group);
        }
        if (plan->set)
            plan->method = NU_WORD_SET;
        else {
#ifdef NOJUMPTRIE
            if (!plan->group.words_only)
                continue;
#endif
            if (!PERL_ENABLE_TRIE_OPTIMISATION || plan->group.count > U16_MAX)
                continue;
            if (!limit) {
                limit = get_sv(RE_TRIE_MAXBUF_NAME, GV_ADD);
                if (!SvIOK(limit))
                    sv_setiv(limit, RE_TRIE_MAXBUF_INIT);
            }
            if (SvIV(limit) < 0)
                continue;
            plan->method = plan->group.words_only ? NU_WORD_TRIE : NU_JUMP_TRIE;
        }
        if (plan->group.nested) {
            /* The outer plan owns these words, including their diagnostics. */
            for (U32 j = i + 1; j < plan->group.after; j++)
                tree->analysis[j].alternatives = 0;
            i = plan->group.after - 1;
        }
    }
}

/* Return the length of the leftmost longest stretch of known
 * characters. Only a nonzero result sets *start. A disagreement
 * (UV_MAX) breaks a run but leaves later columns usable. */
static U32
S_iirex_longest_run(const UV *columns, U32 count, U32 *start)
{
    PERL_ARGS_ASSERT_IIREX_LONGEST_RUN;

    U32 best = 0, run = 0;
    for (U32 col = 0; col < count; col++) {
        run = columns[col] == UV_MAX ? 0 : run + 1;
        if (run > best) {
            *start = col + 1 - run;
            best = run;
        }
    }
    return best;
}

/* Compare the first exact word of each arm by character position.
 * A differing character only rules out its own column. For example,
 * acde|bcde still requires "cde" one character after the group starts.
 * The word is an AST literal, so the analysis also works without tries. */
static void
S_iirex_shared_word(pTHX_ const struct iirex_tree *tree, U32 id, iirex_width offset,
                    iirex_literal_check *checks)
{
    PERL_ARGS_ASSERT_IIREX_SHARED_WORD;

    iirex_node * const *nodes = tree->nodes;
    const U32 choice = tree->analysis[id].alternatives;
    const iirex_alternatives *group = &tree->choices[choice].group;
    U32 first = 0;
    U32 count = U8_MAX;
    UV columns[U8_MAX];

    for (U32 arm = iirex_leaf_arm(nodes, group->first, group->after);
         arm < group->after;
         arm = iirex_next_arm(nodes, arm, group->after, group->nested))
    {
        if (arm + 1 == nodes[arm]->after)
            return;
        const iirex_node *word = nodes[arm + 1];
        if (word->kind != NU_LITERAL || !IS_EXACT_OR_NF(word->op)
            || word->quantified || !IIREX_LITERAL(word).match_length)
            return;
        const U8 *p = (const U8 *)tree->literals + IIREX_OFFSET(word);
        const U8 *end = p + IIREX_LITERAL(word).match_length;
        U32 col = 0;
        while (col < count && p < end) {
            STRLEN len = 1;
            const UV cp = tree->utf8 ? valid_utf8_to_uv(p, &len) : *p;
            if (!first)
                columns[col] = cp;
            else if (columns[col] != cp)
                columns[col] = UV_MAX;
            p += len;
            col++;
        }
        count = col;
        if (!first)
            first = arm + 1;
    }

    iirex_choice_plan *plan = &tree->choices[choice];
    while (plan->prefix_chars < count && columns[plan->prefix_chars] != UV_MAX)
        plan->prefix_chars++;
    if (plan->prefix_chars)
        plan->prefix_word = first;

    U32 start = 0;
    const U32 best = iirex_longest_run(columns, count, &start);
    if (best <= iirex_least_check(checks, offset))
        return;

    const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(nodes[first]);
    const U8 *p = tree->utf8 ? utf8_hop(text, start) : text + start;
    const U8 *end = tree->utf8 ? utf8_hop(p, best) : p + best;
    offset.min += MIN(start, OPTIMIZE_INFTY - offset.min);
    offset.max += MIN(start, OPTIMIZE_INFTY - offset.max);
    iirex_literal_check check = { 0 };
    check.id = first;
    check.choice = choice;
    check.offset = offset;
    check.skip = p - text;
    check.bytes = end - p;
    check.chars = best;
    iirex_offer_check(tree, checks, &check, NU_TIE_FIRST);
}

/* Stack the columns of each arm after those of the first arm. Finishing
 * an arm intersects the two ranges and releases the temporary columns.
 * UV_MAX stands for an unknown character, so NUL remains searchable.
 * Bound the scratch space independently of nested repetition counts. */
#define IIREX_COLUMN_LIMIT 8192
static U32
S_iirex_fixed_columns(const struct iirex_tree *tree, U32 root,
                       const iirex_width_entry *widths, U32 *base, UV *columns)
{
    PERL_ARGS_ASSERT_IIREX_FIXED_COLUMNS;

    iirex_node * const *nodes = tree->nodes;
    U32 used = 0;
    for (U32 i = root; i < nodes[root]->after; ) {
        const iirex_node *node = nodes[i];
        const iirex_width body = widths[i].body;
        base[i] = used;
        if (body.min != body.max || body.max > IIREX_COLUMN_LIMIT - used)
            return 0;

        if (node->kind == NU_SEQUENCE || node->kind == NU_CHOICE
            || node->kind == NU_CAPTURE || node->kind == NU_RESET
            || node->kind == NU_ATOMIC)
        {
            if (i + 1 < node->after) {
                i++;
                continue;
            }
        }
        else if (node->kind == NU_LITERAL && IS_EXACT_OR_NF(node->op)) {
            const U8 *p = (const U8 *)tree->literals + IIREX_OFFSET(node);
            const U8 *end = p + IIREX_LITERAL(node).match_length;
            while (p < end) {
                STRLEN len = 1;
                if (used == IIREX_COLUMN_LIMIT)
                    return 0;
                columns[used++] = tree->utf8 ? valid_utf8_to_uv(p, &len) : *p;
                p += len;
            }
        }
        else {
            /* Assertions consume no text. Other opaque nodes can still
             * locate a following literal if their width is known. */
            for (SSize_t k = 0; k < body.min; k++)
                columns[used++] = UV_MAX;
        }

        const U32 next = node->after;
        for (;;) {
            const iirex_node *done = nodes[i];
            const U32 start = base[i];
            const U32 width = used - start;
            if (width != widths[i].body.min)
                return 0;
            if (i == root)
                return used;       /* Only the first iteration is required. */
            if (width && done->quantified) {
                if (done->repeat_min != done->repeat_max
                    || done->repeat_min > (IIREX_COLUMN_LIMIT - start) / width)
                    return 0;
                used = start + width * done->repeat_min;
                for (U32 j = start + width; j < used; j += width)
                    Copy(columns + start, columns + j, width, UV);
            }
            const U32 parent = done->parent;
            if (done->kind == NU_SEQUENCE && i != parent + 1) {
                const U32 first = base[parent];
                if (start - first != used - start)
                    return 0;
                for (U32 k = 0; k < used - start; k++) {
                    if (columns[first + k] != columns[start + k])
                        columns[first + k] = UV_MAX;
                }
                used = start;
            }
            if (nodes[parent]->after != next)
                break;
            i = parent;
        }
        i = next;
    }
    return 0;
}

/* A variable prefix loses the alignment used by the column pass.
 * Instead, keep one occurrence of each candidate word per arm. Every
 * successful path must consume that occurrence in its chosen arm, so
 * the enclosing range of their offsets is a safe search window.
 *
 * Limit candidates from the first arm to bound both scratch space and
 * comparisons per literal. Missing a word only costs a search shortcut. */
#ifndef IIREX_OPTIMIZE_SHARED_LITERALS
#  define IIREX_OPTIMIZE_SHARED_LITERALS 1
#endif

static void
S_iirex_shared_literals(pTHX_ struct iirex_tree *tree, U32 choice,
                        const iirex_position *pos, const iirex_width_entry *widths)
{
    PERL_ARGS_ASSERT_IIREX_SHARED_LITERALS;

    struct candidate {
        U32 id;
        U32 seen;
        SSize_t latest_min;
        iirex_width offset;
    } words[8];
    U32 count = 0;
    iirex_node * const *nodes = tree->nodes;
    const iirex_alternatives *group = &tree->choices[choice].group;
    const U32 first = iirex_leaf_arm(nodes, group->first, group->after);
    for (U32 arm = first; arm < group->after;
         arm = iirex_next_arm(nodes, arm, group->after, group->nested))
    {
        for (U32 i = arm + 1; i < nodes[arm]->after; ) {
            const iirex_node *node = nodes[i];
            const U32 id = i;
            i = node->after;
            if (!node->repeat_min || node->repeat_min > node->repeat_max)
                continue;
            /* Descend through mandatory wrappers with a single path.
             * Skip assertions, conditionals and choices within the arm. */
            if (node->kind == NU_SEQUENCE
                || ((node->kind == NU_CAPTURE || node->kind == NU_CHOICE
                     || node->kind == NU_RESET || node->kind == NU_ATOMIC)
                    && id + 1 < i && nodes[id + 1]->after == i))
            {
                i = id + 1;
                continue;
            }
            if (node->kind != NU_LITERAL || !IS_EXACT_OR_NF(node->op)
                || !IIREX_LITERAL(node).match_length)
                continue;
            U32 j = 0;
            for (; j < count; j++) {
                const iirex_node *word = nodes[words[j].id];
                if (IIREX_LITERAL(node).match_length == IIREX_LITERAL(word).match_length
                    && memEQ(tree->literals + IIREX_OFFSET(node),
                             tree->literals + IIREX_OFFSET(word), IIREX_LITERAL(word).match_length))
                    break;
            }
            if (j == count) {
                if (arm != first)
                    continue;
                words[j].id = id;
                words[j].offset = pos[id].offset;
                words[j].latest_min = pos[id].offset.min;
                words[j].seen = arm;
                if (++count == C_ARRAY_LENGTH(words))
                    break;
            }
            else if (words[j].seen != arm) {
                words[j].seen = arm;
                words[j].latest_min = MAX(words[j].latest_min, pos[id].offset.min);
                iirex_width *range = &words[j].offset;
                range->min = MIN(range->min, pos[id].offset.min);
                range->max = MAX(range->max, pos[id].offset.max);
            }
        }
        U32 kept = 0;
        for (U32 j = 0; j < count; j++) {
            if (words[j].seen == arm)
                words[kept++] = words[j];
        }
        count = kept;
        if (!count)
            return;
    }

    for (U32 j = 0; j < count; j++) {
        const U32 id = words[j].id;
        iirex_literal_check check = { 0 };
        check.choice = choice;
        check.id = id;
        check.offset = words[j].offset;
        check.latest_min = words[j].latest_min;
        check.chars = widths[id].body.min;
        check.bytes = IIREX_LITERAL(nodes[id]).match_length;
        iirex_offer_check(tree, tree->search.checks, &check, NU_TIE_FIRST);
    }
}

/* Try the first words even if the complete arms have different
 * widths. For more complex arms, align fixed-width bodies by column
 * when they fit the scratch budget. Otherwise allow_interior lets
 * us search for whole words at different offsets in different arms. */
static void
S_iirex_shared_words(pTHX_ struct iirex_tree *tree, const iirex_position *pos,
                      const iirex_width_entry *widths, bool allow_interior)
{
    PERL_ARGS_ASSERT_IIREX_SHARED_WORDS;

    if (!tree->choices)
        return;
    UV *columns = NULL;
    U32 *base = NULL;
    for (U32 id = 0; id < tree->count; id++) {
        const U32 choice = tree->analysis[id].alternatives;
        if (!pos[id].required || !choice
            || tree->nodes[id]->kind == NU_ASSERTION)
            continue;
        iirex_width offset = pos[id].offset;
        iirex_shared_word(tree, id, offset, tree->search.checks);

        /* The first-word pass already covers literal alternatives and
         * retains their prefix for joining to a preceding search run. */
        const SSize_t least = iirex_least_check(tree->search.checks, offset);
        const iirex_width body = widths[id].body;
        if (tree->choices[choice].group.words_only)
            continue;
        if (body.min != body.max || body.min > IIREX_COLUMN_LIMIT / 2) {
            if (IIREX_OPTIMIZE_SHARED_LITERALS && allow_interior)
                iirex_shared_literals(tree, choice, pos, widths);
            continue;
        }
        if (body.min <= least)
            continue;
        if (!columns) {
            Newx(columns, IIREX_COLUMN_LIMIT, UV);
            SAVEFREEPV(columns);
            Newx(base, tree->count, U32);
            SAVEFREEPV(base);
        }
        const U32 count = iirex_fixed_columns(tree, id, widths, base, columns);
        U32 start = 0;
        const U32 best = iirex_longest_run(columns, count, &start);
        if (best <= least)
            continue;

        SV *text = sv_2mortal(newSVpvs(""));
        for (U32 col = start; col < start + best; col++) {
            U8 bytes[UTF8_MAXBYTES + 1];
            bytes[0] = (U8)columns[col];
            const STRLEN len = tree->utf8 ? uv_to_utf8(bytes, columns[col]) - bytes : 1;
            sv_catpvn(text, (const char *)bytes, len);
        }
        offset.min += MIN(start, OPTIMIZE_INFTY - offset.min);
        offset.max += MIN(start, OPTIMIZE_INFTY - offset.max);
        iirex_literal_check check = { 0 };
        check.id = id + 1;
        check.choice = choice;
        check.offset = offset;
        check.assembled = text;
        check.bytes = SvCUR(text);
        check.chars = best;
        iirex_offer_check(tree, tree->search.checks, &check, NU_TIE_FIRST);
    }
}
#undef IIREX_COLUMN_LIMIT

/* A borrowed byte slice from the literal pool or a mortal SV.
 * An accumulator can move when extended. Keep the word returned
 * by iirex_word_append() in place of its input, and stop extending
 * the owner before sharing a finished word with another node.
 * The compiler's temporary scope keeps the mortal SV alive through
 * emission, even after the planner releases its scratch tables. */
struct iirex_word {
    const char *text;
    U32 bytes;
};

/* Bound the text expanded from fixed repeats. A shorter check found by
 * the ordinary literal pass remains valid when a word is abandoned. */
#define IIREX_WORD_LIMIT 4096

/* A call enters inside the target capture's quantifier. Record its
 * unquantified text once, including nested captures. A forward call
 * can then use the same bytes as a backward call.
 *
 * A sequence's word repeats each child's word by its count, so
 * (?:a{2}b){2} requires "aabaab". Only a fixed count qualifies. */
static iirex_word *
S_iirex_body_words(pTHX_ const struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_BODY_WORDS;

    iirex_node * const *nodes = tree->nodes;
    iirex_word *words;
    Newxz(words, tree->count, iirex_word);
    SAVEFREEPV(words);

    /* A call matches its group's body again, so it is one word when
     * the group is. The group can come before or after the call, and
     * the nodes are visited last to first, so a call to an earlier
     * group is only known on a second pass. In (a)+((?1))fox that
     * makes the second group "a" as well. */
    unsigned passes = 1;
    for (unsigned pass = 0; pass < passes; pass++)
    for (U32 i = tree->count; i-- > 0; ) {
        const iirex_node *node = nodes[i];
        if (node->kind == NU_CALL && IIREX_REF(node).target) {
            const U32 target = tree->captures[IIREX_REF(node).target].node;
            if (target < i)
                passes = 2;
            words[i] = words[target];
        }
        else if (node->kind == NU_LITERAL && IS_EXACT_OR_NF(node->op)) {
            words[i].text = tree->literals + IIREX_OFFSET(node);
            words[i].bytes = IIREX_LITERAL(node).match_length;
        }
        else if (node->kind == NU_SEQUENCE) {
            /* A leading repeat appends to an empty string, not undef. */
            iirex_word span = { "", 0 };
            SV *text = NULL;
            for (U32 j = i + 1; j < node->after; j = nodes[j]->after) {
                const iirex_node *part = nodes[j];
                const U32 count = part->repeat_min;
                if ((part->kind == NU_LITERAL && !IIREX_LITERAL(part).match_length)
                    || (!count && !part->repeat_max))
                    continue;
                if (!words[j].bytes || count != part->repeat_max
                    || span.bytes >= IIREX_WORD_LIMIT
                    || words[j].bytes > (IIREX_WORD_LIMIT - span.bytes) / count)
                {
                    span.bytes = 0;
                    break;
                }

                /* Borrow a single word rather than copying it. */
                if (!span.bytes && count == 1) {
                    span = words[j];
                    continue;
                }
                if (!text)
                    text = sv_2mortal(newSVpvn(span.text, span.bytes));
                for (U32 n = 0; n < count; n++)
                    sv_catpvn(text, words[j].text, words[j].bytes);
                span.text = SvPVX(text);
                span.bytes = (U32)SvCUR(text);
            }
            words[i] = span;
        }
        else if ((node->kind == NU_CAPTURE || node->kind == NU_CHOICE
                  || node->kind == NU_RESET || node->kind == NU_ATOMIC)
                 && nodes[i + 1]->after == node->after)
            words[i] = words[i + 1];
    }
    return words;
}

/* A repeated word can contribute to two different checks. In a(b){2,3}c
 * the first two iterations supply "abb" and the last two supply "bbc".
 * The same reasoning applies to a choice of powers of one word, as in
 * (ab|abab). The capture and retry order stay in the original tree. */
static iirex_word
S_iirex_word_unit(const struct iirex_tree *tree, const iirex_word *words, U32 id,
                  bool referred)
{
    PERL_ARGS_ASSERT_IIREX_WORD_UNIT;

    iirex_node * const *nodes = tree->nodes;
    const iirex_node *node = nodes[id];
    const iirex_word empty = { NULL, 0 };
    /* A call matches its group's body again, and a plain backreference
     * repeats what the group matched. Either way a group that is one
     * word yields that word. The text of a backreference counts only if
     * the caller asks for it. */
    if ((node->kind == NU_CALL && IIREX_REF(node).target)
        || (referred && iirex_plain_backref(tree, node)))
        return words[tree->captures[IIREX_REF(node).target].node];
    if (words[id].bytes)
        return words[id];
    if (node->kind != NU_CHOICE && node->kind != NU_CAPTURE
        && node->kind != NU_RESET)
        return empty;

    const iirex_node *unit = NULL;
    for (U32 i = id + 1; i < node->after; i = nodes[i]->after) {
        const iirex_arm arm = iirex_arm_prefix(nodes, i);
        const iirex_node *word = nodes[arm.prefix];
        if (!arm.prefix || arm.continuation != nodes[i]->after
            || !IS_EXACT_OR_NF(word->op))
            return empty;
        if (!unit || IIREX_LITERAL(word).match_length < IIREX_LITERAL(unit).match_length)
            unit = word;
    }
    if (!unit)
        return empty;
    const STRLEN len = IIREX_LITERAL(unit).match_length;
    for (U32 i = id + 1; i < node->after; i = nodes[i]->after) {
        const iirex_node *word = nodes[i + 1];
        if (IIREX_LITERAL(word).match_length % len)
            return empty;
        for (STRLEN j = 0; j < IIREX_LITERAL(word).match_length; j += len) {
            if (memNE(tree->literals + IIREX_OFFSET(unit),
                      tree->literals + IIREX_OFFSET(word) + j, len))
                return empty;
        }
    }
    const iirex_word result = { tree->literals + IIREX_OFFSET(unit), IIREX_LITERAL(unit).match_length };
    return result;
}

/* The caller can shorten or reuse run as soon as we return. Copy
 * the bytes of a winning span into the check's own scalar before
 * the next boundary changes what those bytes mean. */
static void
S_iirex_save_run(pTHX_ struct iirex_tree *tree, SV *run,
                 const iirex_literal_check *span)
{
    PERL_ARGS_ASSERT_IIREX_SAVE_RUN;

    iirex_literal_check offered = *span;
    offered.assembled = run;
    offered.bytes = SvCUR(run);
    iirex_literal_check *check
        = iirex_offer_check(tree, tree->search.checks, &offered, NU_TIE_FIRST);
    if (check)
        check->assembled = sv_2mortal(newSVpvn(SvPVX(run), SvCUR(run)));
}

/* Save a run that has text which a backreference repeats.
 *
 * Such a text is often in the subject because a loop has just read it, so it
 * must not take the place of one that is missing. For \A(?:(ab)|abab)*\1[^z]c a
 * missing 'c' ends the search at once. With "ab" in its place the matcher
 * tries all ways of the loop. So the run replaces the text of its slot only if
 * it implies that text. If the slot is empty, the same goes for the text of the
 * other slot, but a floating run may also stand beside a fixed text. An idle
 * floating text, which the fixed one implies, does not count.
 *
 * With one start a floating run may stand there only if the fixed text is
 * longer. That is then the check that re_intuit_start() looks for. It gives up
 * a floating check, and every other test with it, if the check has often been
 * found where it is of no use. A call-boundary word follows the same rule
 * against the checks already selected, before backreference words are tried. */
static void
S_iirex_save_referred(pTHX_ struct iirex_tree *tree, SV *run,
                      const iirex_literal_check *span, bool from_call)
{
    PERL_ARGS_ASSERT_IIREX_SAVE_REFERRED;

    const enum iirex_check_slot slot = IIREX_CHECK_SLOT(span->offset);
    const iirex_literal_check * const plain = from_call
        ? tree->search.checks : tree->search.plain;
    const iirex_literal_check * const fixed = &plain[NU_CHECK_FIXED];
    const iirex_literal_check * const floating = &plain[NU_CHECK_FLOATING];
    iirex_literal_check * const check = &tree->search.checks[slot];
    iirex_literal_check * const other = &tree->search.checks[
                          slot == NU_CHECK_FIXED ? NU_CHECK_FLOATING : NU_CHECK_FIXED];
    const bool idle = fixed->id && iirex_check_implies(tree, fixed, floating);
    if (slot == NU_CHECK_FLOATING) {
        const bool one_start = (tree->search.anchors & PREGf_ANCH)
                            && !(tree->search.anchors & PREGf_ANCH_MBOL);
        if (one_start && (idle || floating->chars < fixed->chars)
            && span->chars >= fixed->chars)
            return;
        /* See iirex_order_checks(). */
        if (other->chars && span->offset.min < other->offset.min)
            return;
    }
    else if (!idle && other->chars && other->offset.min < span->offset.min)
        return;

    const iirex_literal_check * const hidden = slot == NU_CHECK_FIXED && fixed->chars
                                             ? fixed : floating;
    if (hidden->chars && !(idle && hidden == floating)) {
        iirex_literal_check offered = *span;
        offered.assembled = run;
        offered.bytes = SvCUR(run);
        if (!iirex_check_implies(tree, &offered, hidden))
            return;
    }
    if (from_call) {
        iirex_save_run(tree, run, span);
        return;
    }
    if (!check->referred)
        Zero(check, 1, iirex_literal_check);
    /* An end anchor alone is only looked for if there is no text at all. */
    if (!other->chars)
        Zero(other, 1, iirex_literal_check);
    iirex_save_run(tree, run, span);
}

/* A fixed repeat can exceed the word budget after multiplying nested
 * counts. Keep a prefix of whole literals. A truncated prefix cannot
 * inherit the end anchor or join the text following the repeat. */
static void
S_iirex_repeat_prefix(pTHX_ struct iirex_tree *tree, U32 id,
                       const iirex_position *pos, iirex_word unit)
{
    PERL_ARGS_ASSERT_IIREX_REPEAT_PREFIX;

    const iirex_node *node = tree->nodes[id];
    const STRLEN count = MIN(node->repeat_min, IIREX_WORD_LIMIT / unit.bytes);
    const U8 *p = (const U8 *)unit.text;
    const SSize_t chars = count * (tree->utf8
                        ? utf8_length(p, p + unit.bytes) : unit.bytes);
    if (chars <= iirex_least_check(tree->search.checks, pos->offset))
        return;

    const STRLEN bytes = count * unit.bytes;
    SV *text = sv_2mortal(newSVpvs(""));
    SvGROW(text, bytes + 1);
    repeatcpy(SvPVX(text), unit.text, unit.bytes, count);
    SvCUR_set(text, bytes);
    SvPVX(text)[bytes] = '\0';
    iirex_literal_check check = { 0 };
    check.offset = pos->offset;
    check.chars = chars;
    check.bytes = bytes;
    check.id = id;
    check.assembled = text;
    check.tail = count == node->repeat_min && pos->tail;
    iirex_offer_check(tree, tree->search.checks, &check, NU_TIE_FIRST);
}

/* Set to zero to compare plans without the text found across group
 * boundaries. */
#ifndef IIREX_OPTIMIZE_EDGE_WORDS
#  define IIREX_OPTIMIZE_EDGE_WORDS 1
#endif

/* The text at one end of a node, for one iteration of its body. */
struct iirex_edge_words {
    iirex_word first, last;
};

/* Append count copies of a word. A lone word is borrowed. Otherwise the
 * text is built in *owner, which is extended in place until the caller
 * clears it to keep what it has. */
static iirex_word
S_iirex_word_append(pTHX_ SV **owner, iirex_word left, iirex_word right,
                    U32 count)
{
    PERL_ARGS_ASSERT_IIREX_WORD_APPEND;

    if (!left.bytes && count == 1)
        return right;
    if (!*owner || left.text != SvPVX(*owner))
        /* Appending to an undefined scalar would warn. */
        *owner = sv_2mortal(newSVpvn(left.bytes ? left.text : "", left.bytes));
    for (U32 n = 0; n < count; n++)
        sv_catpvn(*owner, right.text, right.bytes);
    const iirex_word joined = { SvPVX(*owner), (U32)SvCUR(*owner) };
    return joined;
}

/* Walk one sequence, keeping the text that must end at the current
 * position. A child that is one whole word extends it. Any other
 * mandatory child replaces it with the text that ends that child, and
 * an optional child clears it. The text before the first such break
 * starts the sequence, and what is left at the end finishes it.
 *
 * With positions, also offer the text straddling each boundary as a
 * check. In (?:.,){2}c the last iteration ends in a comma, so ",c" is
 * required across the boundary between the group and the c. */
static void
S_iirex_sequence_edges(pTHX_ struct iirex_tree *tree, const iirex_word *words,
                       iirex_edge_words *edges, const iirex_position *pos,
                       const iirex_width_entry *widths, U32 seq, bool from_call)
{
    PERL_ARGS_ASSERT_IIREX_SEQUENCE_EDGES;

    iirex_node * const *nodes = tree->nodes;
    const iirex_word empty = { NULL, 0 };
    iirex_word tail = empty;
    SV *owner = NULL;
    SV *run = NULL;
    bool leading = !pos;

    for (U32 i = seq + 1; i < nodes[seq]->after; i = nodes[i]->after) {
        const iirex_node *node = nodes[i];
        /* A lookaround consumes nothing, but a verb inside it runs
         * before the text that follows. In /(?=a(*COMMIT)b)abc/ a
         * start without "abc" can still reach the verb and end the
         * search, so the opening text stops here. A call or a pattern
         * built at run time might reach a verb too, and the test of a
         * property that is not defined yet can die. An unnamed ACCEPT
         * or FAIL leaves the following text required. A name from
         * either one can be reported even if the outer match fails.
         * This limits only the reduced plan. The full plan is made
         * when no verb can run, and there the text after the
         * lookaround is required. */
        if (!pos && tree->search.prefix_end < tree->count
            && node->kind == NU_ASSERTION && node->repeat_max)
        {
            bool cut = false;
            for (U32 j = i + 1; j < node->after && !cut; j++) {
                const iirex_node *inner = nodes[j];
                if (inner->kind == NU_VERB)
                    cut = IIREX_LABEL(inner)
                       || (IIREX_VERB(inner) != NU_ACCEPT
                           && IIREX_VERB(inner) != NU_FAIL);
                else
                    cut = inner->kind == NU_CALL
                       || iirex_is_late_set(tree, inner)
                       || (inner->kind == NU_EVAL
                           && IIREX_EVAL(inner).mode == NU_DYNAMIC_EVAL);
            }
            if (cut) {
                if (leading) {
                    edges[seq].first = tail;
                    owner = NULL;
                    leading = FALSE;
                }
                tail = empty;
                continue;
            }
        }
        if ((node->kind == NU_LITERAL && !IIREX_LITERAL(node).match_length)
            || node->kind == NU_ASSERTION || node->kind == NU_BOUNDARY
            || node->kind == NU_ANCHOR || !node->repeat_max)
            continue;

        const bool mandatory = node->repeat_min
                            && node->repeat_min <= node->repeat_max;
        const bool whole = mandatory && words[i].bytes
                        && node->repeat_min == node->repeat_max
                        && words[i].bytes <= IIREX_WORD_LIMIT / node->repeat_min;
        /* A repeated word starts and ends with its minimum count of
         * copies, whatever the maximum is. */
        const bool word = mandatory && words[i].bytes
                       && words[i].bytes <= IIREX_WORD_LIMIT;
        const iirex_word head = !mandatory ? empty
                              : word ? words[i] : edges[i].first;
        const U32 copies = word ? MIN(node->repeat_min,
                                      IIREX_WORD_LIMIT / words[i].bytes) : 1;
        const bool fits = head.bytes
            && tail.bytes + head.bytes * copies <= IIREX_WORD_LIMIT;

        if (leading && !whole) {
            /* The owner is not reused, so this text stays as it is. */
            edges[seq].first = fits
                ? iirex_word_append(&owner, tail, head, copies) : tail;
            owner = NULL;
            leading = FALSE;
        }
        if (pos && pos[i].required && tail.bytes && fits) {
            const U8 *t = (const U8 *)tail.text;
            const U8 *h = (const U8 *)head.text;
            const SSize_t before = tree->utf8
                ? (SSize_t)utf8_length(t, t + tail.bytes) : (SSize_t)tail.bytes;
            const SSize_t after = copies * (tree->utf8
                ? (SSize_t)utf8_length(h, h + head.bytes) : (SSize_t)head.bytes);
            iirex_literal_check span = { 0 };
            span.id = i;
            span.offset = pos[i].offset;
            span.chars = before + after;
            /* A whole word keeps its place before an end anchor. */
            span.tail = whole && pos[i].tail;
            if (span.offset.min >= before) {
                span.offset.min -= before;
                if (span.offset.max != OPTIMIZE_INFTY)
                    span.offset.max -= before;
                if (!run)
                    run = sv_2mortal(newSVpvs(""));
                sv_setpvn(run, tail.text, tail.bytes);
                for (U32 n = 0; n < copies; n++)
                    sv_catpvn(run, head.text, head.bytes);
                if (from_call)
                    iirex_save_referred(tree, run, &span, TRUE);
                else
                    iirex_save_run(tree, run, &span);
            }
        }

        /* A child that is not one word still begins and ends with
         * known text, such as the common ending of a choice of words.
         * Its last iteration ends where the child does. */
        if (pos && pos[i].required && mandatory && !word) {
            for (int end = 0; end < 2; end++) {
                const iirex_word edge = end ? edges[i].last : edges[i].first;
                if (!edge.bytes)
                    continue;
                const U8 *e = (const U8 *)edge.text;
                const SSize_t chars = tree->utf8
                    ? (SSize_t)utf8_length(e, e + edge.bytes) : (SSize_t)edge.bytes;
                iirex_literal_check span = { 0 };
                span.id = i;
                span.offset = pos[i].offset;
                span.chars = chars;
                if (end) {
                    const iirex_width width =
                        iirex_quantified_width(node, widths[i].body, FALSE);
                    if (width.min < chars)
                        continue;
                    span.offset.min += width.min - chars;
                    if (width.max == OPTIMIZE_INFTY)
                        span.offset.max = OPTIMIZE_INFTY;
                    else if (span.offset.max != OPTIMIZE_INFTY)
                        span.offset.max += width.max - chars;
                }
                if (!run)
                    run = sv_2mortal(newSVpvs(""));
                sv_setpvn(run, edge.text, edge.bytes);
                if (from_call)
                    iirex_save_referred(tree, run, &span, TRUE);
                else
                    iirex_save_run(tree, run, &span);
            }
        }

        if (whole)
            tail = fits ? iirex_word_append(&owner, tail, head, copies) : empty;
        else {
            owner = NULL;
            tail = !mandatory ? empty
                 : word ? iirex_word_append(&owner, empty, head, copies)
                 : edges[i].last;
        }
    }
    if (leading)
        edges[seq].first = tail;
    edges[seq].last = tail;
}

/* Find the text at both ends of every node, children first, then use
 * it in each sequence that every match goes through. A group passes on
 * the ends of its only arm: an atomic group, a capture and a repeat of
 * at least one all begin and end with the text of their body. */
static void
S_iirex_edge_runs(pTHX_ struct iirex_tree *tree, const iirex_word *words,
                  const iirex_position *pos, const iirex_width_entry *widths,
                  bool from_call)
{
    PERL_ARGS_ASSERT_IIREX_EDGE_RUNS;

    iirex_node * const *nodes = tree->nodes;
    iirex_edge_words *edges;
    Newxz(edges, tree->count, iirex_edge_words);
    SAVEFREEPV(edges);

    /* With a verb in the pattern only the opening text is safe to
     * require. A verb is reached only after the text before it has
     * matched, on every path, so that text is in every match and its
     * absence never hides a start at which a verb would have fired. A
     * verb, like any child that is not plain text, ends the opening
     * text of its sequence. */
    const bool opening_only = !widths;
    const bool call_edges = from_call && !opening_only && tree->features.calls
                         && !tree->search.has_code && !tree->features.late_sets
                         && !IIREX_PENDING_FOLD(tree);
    if (from_call && !call_edges)
        return;
    iirex_word *without_calls = NULL;
    iirex_edge_words *called = NULL;
    if (call_edges) {
        U8 *contains_call;
        Newxz(contains_call, tree->count, U8);
        SAVEFREEPV(contains_call);
        Newx(without_calls, tree->count, iirex_word);
        SAVEFREEPV(without_calls);
        Copy(words, without_calls, tree->count, iirex_word);
        Newxz(called, tree->count, iirex_edge_words);
        SAVEFREEPV(called);
        for (U32 i = tree->count; i-- > 0; ) {
            if (nodes[i]->kind == NU_CALL)
                contains_call[i] = TRUE;
            if (contains_call[i]) {
                Zero(&without_calls[i], 1, iirex_word);
                if (i)
                    contains_call[nodes[i]->parent] = TRUE;
            }
        }
    }

    /* Find group edges with calls unknown, then substitute those edges at
     * calls just once. The ordinary pass has already made its checks. */
    const unsigned passes = call_edges ? 2 : 1;
    for (unsigned pass = 0; pass < passes; pass++) {
        const iirex_word *active = call_edges ? without_calls : words;
        if (call_edges && pass == 1) {
            for (U32 i = 0; i < tree->count; i++)
                if (nodes[i]->kind == NU_CALL)
                    called[i] = edges[iirex_call_body(tree, nodes[i])];
        }
        if (pass)
            Zero(edges, tree->count, iirex_edge_words);

        for (U32 i = tree->count; i-- > 0; ) {
            const iirex_node *node = nodes[i];
            if (call_edges && pass == 1 && node->kind == NU_CALL)
                edges[i] = called[i];
            else if (active[i].bytes && active[i].bytes <= IIREX_WORD_LIMIT)
                edges[i].first = edges[i].last = active[i];
            else if (node->kind == NU_SEQUENCE)
                iirex_sequence_edges(tree, active, edges, NULL, NULL, i, FALSE);
            else if (node->kind == NU_CAPTURE || node->kind == NU_CHOICE
                     || node->kind == NU_RESET || node->kind == NU_ATOMIC)
            {
                /* Every arm begins with the text they all begin with, and
                 * likewise at the end. Both are parts of the first arm. */
                iirex_edge_words common = edges[i + 1];
                for (U32 arm = nodes[i + 1]->after; arm < node->after;
                     arm = nodes[arm]->after)
                {
                    const iirex_word a = edges[arm].first, b = edges[arm].last;
                    U32 n = 0;
                    while (n < common.first.bytes && n < a.bytes
                           && common.first.text[n] == a.text[n])
                        n++;
                    /* Do not end inside a character of either arm. */
                    while (tree->utf8 && n
                           && ((n < common.first.bytes
                                && UTF8_IS_CONTINUATION(common.first.text[n]))
                               || (n < a.bytes && UTF8_IS_CONTINUATION(a.text[n]))))
                        n--;
                    common.first.bytes = n;

                    n = 0;
                    while (n < common.last.bytes && n < b.bytes
                           && common.last.text[common.last.bytes - 1 - n]
                              == b.text[b.bytes - 1 - n])
                        n++;
                    /* Nor start inside one. Equal bytes from a start byte
                     * on are whole characters in both. */
                    while (tree->utf8 && n
                           && UTF8_IS_CONTINUATION(
                                  common.last.text[common.last.bytes - n]))
                        n--;
                    common.last.text += common.last.bytes - n;
                    common.last.bytes = n;
                }
                edges[i] = common;
            }
        }
        if (call_edges && pass == 0)
            continue;
        if (opening_only) {
            const iirex_word open = edges[0].first;
            if (open.bytes) {
                const U8 *t = (const U8 *)open.text;
                iirex_literal_check span = { 0 };
                /* Any node will do to mark the check as present. */
                span.id = 1;
                span.chars = tree->utf8 ? (SSize_t)utf8_length(t, t + open.bytes)
                                        : (SSize_t)open.bytes;
                SV *run = sv_2mortal(newSVpvn(open.text, open.bytes));
                iirex_save_run(tree, run, &span);
            }
            return;
        }
        const bool had_fixed = call_edges && tree->search.checks[NU_CHECK_FIXED].chars;
        for (U32 seq = 0; seq < tree->count; seq++) {
            if (nodes[seq]->kind == NU_SEQUENCE && pos[seq].required)
                iirex_sequence_edges(tree, active, edges, pos, widths, seq, call_edges);
        }
        /* At one start a new fixed check can hide the floating check.
         * Keep the latter when the earlier plan did not have a fixed one. */
        if (call_edges && !had_fixed) {
            iirex_literal_check *fixed = &tree->search.checks[NU_CHECK_FIXED];
            const iirex_literal_check *floating = &tree->search.checks[NU_CHECK_FLOATING];
            const bool one_start = (tree->search.anchors & PREGf_ANCH)
                                && !(tree->search.anchors & PREGf_ANCH_MBOL);
            if (one_start && floating->chars && iirex_check_fits(tree, floating))
                Zero(fixed, 1, iirex_literal_check);
        }
    }
}

/* Work one required sequence at a time. At a variable repeat the
 * minimum copies belong to both the run ending here and the one
 * starting here. Save the first before trimming the buffer to the
 * shared copies. Only the second run slides as the count grows.
 *
 * With 'referred' only the runs that have the text of a backreference are
 * offered. That is done last, when the other texts are known. */
static void
S_iirex_word_runs(pTHX_ struct iirex_tree *tree, const iirex_position *pos,
                  const iirex_width_entry *widths, bool referred)
{
    PERL_ARGS_ASSERT_IIREX_WORD_RUNS;

    iirex_node * const *nodes = tree->nodes;
    const iirex_word *words = iirex_body_words(tree);
    const iirex_word empty = { NULL, 0 };
    SV *run = NULL;
    if (referred)
        Copy(tree->search.checks, tree->search.plain, NU_CHECK_SLOTS, iirex_literal_check);
    for (U32 seq = 0; seq < tree->count; seq++) {
        if (nodes[seq]->kind != NU_SEQUENCE || !pos[seq].required)
            continue;
        iirex_literal_check span = { 0 };
        bool extended = FALSE;
        for (U32 i = seq + 1; i < nodes[seq]->after; i = nodes[i]->after) {
            const iirex_node *node = nodes[i];
            if ((node->kind == NU_LITERAL && !IIREX_LITERAL(node).match_length)
                || node->kind == NU_ASSERTION
                || node->kind == NU_BOUNDARY || node->kind == NU_ANCHOR)
                continue;
            const iirex_word unit = pos[i].required
                                  ? iirex_word_unit(tree, words, i, referred)
                                  : empty;
            /* Keep expansion bounded even for nested large counts. A
             * shorter check from the ordinary literal pass remains valid. */
            const STRLEN used = span.id ? SvCUR(run) : 0;
            if (!unit.bytes || used >= IIREX_WORD_LIMIT
                || node->repeat_min > (IIREX_WORD_LIMIT - used) / unit.bytes) {
                /* A shared prefix extends the preceding run even when
                 * the rest of the alternatives have no text in common. */
                const U32 choice = tree->analysis[i].alternatives;
                if (used && pos[i].required && choice
                    && node->kind != NU_ASSERTION) {
                    const iirex_choice_plan *plan = &tree->choices[choice];
                    if (plan->prefix_chars) {
                        const U8 *p = (const U8 *)tree->literals
                                    + IIREX_OFFSET(nodes[plan->prefix_word]);
                        STRLEN len = tree->utf8
                                   ? utf8_hop(p, plan->prefix_chars) - p
                                   : plan->prefix_chars;
                        sv_catpvn(run, (const char *)p, len);
                        span.chars += plan->prefix_chars;
                        span.tail = FALSE;
                        extended = TRUE;
                    }
                }
                if (span.referred)
                    iirex_save_referred(tree, run, &span, FALSE);
                else if (extended && !referred)
                    iirex_save_run(tree, run, &span);
                if (!referred && unit.bytes && node->kind == NU_LITERAL
                    && node->repeat_min == node->repeat_max)
                    iirex_repeat_prefix(tree, i, &pos[i], unit);
                span.id = 0;
                span.referred = false;
                extended = FALSE;
                continue;
            }
            if (!run)
                run = sv_2mortal(newSVpvs(""));
            if (!span.id) {
                SvCUR_set(run, 0);
                span.id = i;
                span.offset = pos[i].offset;
                span.chars = 0;
            }
            const iirex_width width =
                iirex_quantified_width(node, widths[i].body, FALSE);
            const STRLEN start = SvCUR(run);
            for (U32 n = 0; n < node->repeat_min; n++)
                sv_catpvn(run, unit.text, unit.bytes);
            span.chars += width.min;
            span.tail = pos[i].tail;
            span.referred |= node->kind == NU_BACKREF;
            extended |= node->quantified || node->kind != NU_LITERAL;
            if (width.min != width.max) {
                if (span.referred)
                    iirex_save_referred(tree, run, &span, FALSE);
                else if (!referred)
                    iirex_save_run(tree, run, &span);
                sv_chop(run, SvPVX(run) + start);
                span.id = i;
                span.chars = width.min;
                span.referred = node->kind == NU_BACKREF;
                span.offset = pos[i].offset;
                if (width.max == OPTIMIZE_INFTY)
                    span.offset.max = OPTIMIZE_INFTY;
                else
                    span.offset.max += MIN(width.max - width.min,
                                            OPTIMIZE_INFTY - span.offset.max);
                const iirex_literal_check *fixed
                    = &tree->search.checks[NU_CHECK_FIXED];
                extended = fixed->id && (fixed->offset.min != span.offset.min
                                         || fixed->chars != width.min);
            }
            else if (span.id != i)
                extended = TRUE;
        }
        if (span.referred)
            iirex_save_referred(tree, run, &span, FALSE);
        else if (extended && !referred)
            iirex_save_run(tree, run, &span);
    }
    if (IIREX_OPTIMIZE_EDGE_WORDS && !referred)
        iirex_edge_runs(tree, words, pos, widths, FALSE);
}

#undef IIREX_WORD_LIMIT

/* THEN retries the next arm of the innermost enclosing alternation.
 * A trie retry does not provide that branch backtracking frame. */
static void
S_iirex_keep_then_branches(struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_KEEP_THEN_BRANCHES;

    iirex_node * const *nodes = tree->nodes;
    for (U32 i = 0; i < tree->count; i++) {
        if (nodes[i]->kind != NU_VERB || IIREX_VERB(nodes[i]) != NU_THEN)
            continue;
        U32 parent = nodes[i]->parent;
        while (parent && !tree->analysis[parent].alternatives)
            parent = nodes[parent]->parent;
        const U32 choice = tree->analysis[parent].alternatives;
        if (choice)
            tree->choices[choice].method = NU_BRANCHES;
    }
}

/* A start-class probe can be limited to the length of the stored
 * word. A sharp s can consume two subject characters. */
static bool
S_iirex_word_start_class(pTHX_ const struct iirex_tree *tree, const iirex_node *word,
                          SSize_t max)
{
    PERL_ARGS_ASSERT_IIREX_WORD_START_CLASS;

    const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(word);
    const SSize_t chars = tree->utf8
        ? (SSize_t)utf8_length(text, text + IIREX_LITERAL(word).match_length)
        : IIREX_LITERAL(word).match_length;
    return max <= chars;
}

/* Reuse an emitted test that must run at the start of the match.
 * An optional prefix of positive width rules this out, even when its
 * minimum width is zero. Leave runtime property resolution to the
 * executor. Node zero can be a trie for the whole pattern, so return
 * tree->count when there is no suitable node. */
static U32
S_iirex_start_class(pTHX_ const struct iirex_tree *tree, const iirex_position *pos,
                     const iirex_width_entry *widths)
{
    PERL_ARGS_ASSERT_IIREX_START_CLASS;

    for (U32 i = 0; i < tree->search.prefix_end; i++) {
        const iirex_node *node = tree->nodes[i];
        if (node->kind == NU_EVAL) {
            /* An optimistic block has no say in which starts run. */
            if (IIREX_EVAL(node).mode == NU_OPTIMISTIC_EVAL)
                continue;
            return tree->count;
        }
        if (!pos[i].required || pos[i].offset.max)
            continue;
        const U32 choice = tree->analysis[i].alternatives;
        if (choice && tree->nodes[i]->kind != NU_ASSERTION) {
            const iirex_choice_plan *plan = &tree->choices[choice];
            if (plan->method == NU_BRANCHES || plan->group.has_empty)
                continue;
            if (plan->method == NU_SINGLE_WORD) {
                const iirex_node *word = tree->nodes[plan->group.first + 1];
                /* A long word is emitted as an LEXACTF, as below. */
                if (IIREX_LITERAL(word).match_length > U8_MAX
                    || !iirex_word_start_class(tree, word, widths[i].body.max))
                    return tree->count;
            }
            /* A verb after the word of an arm is no obstacle. The
             * search finds the starts where the trie accepts a word,
             * and at any other start the trie fails before the verb
             * runs, so no mark or cut is skipped. */
            return i;
        }
        if (node->kind == NU_LITERAL && node->op == EXACTFS) {
            const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(node);
            /* The search for a word compares fewer starts in full than a
             * class of its first characters tries, and it can be the whole
             * match. Most characters of a subject in another script fail
             * the class sooner, so a word that begins with one keeps it.
             * Under /l what can start the word depends on the locale. */
            return IIREX_LITERAL(node).match_length && isASCII(*text)
                   && node->fold_charset != REGEX_LOCALE_CHARSET
                   && iirex_word_start_class(tree, node, widths[i].body.max)
                 ? i : tree->count;
        }
        if (node->kind == NU_LITERAL && IIREX_LITERAL(node).match_length && isEXACTFish(node->op)) {
            /* find_byclass() does not handle LEXACTF. */
            if (IIREX_LITERAL(node).match_length > U8_MAX)
                return tree->count;
            /* A sharp s under /iaa can match two long s characters.
             * Under /di it can match two ASCII s characters on a
             * UTF-8 subject, even in a byte pattern.
             * A check string even within the literal (e.g. the '_'
             * in /_\xdf/iaa) can shorten the probe window. Without
             * checks or a continuation the full subject is available. */
            if ((node->op == EXACTFAA_NO_TRIE || node->op == EXACTF)
                && !tree->search.checks[NU_CHECK_FIXED].id
                && !tree->search.checks[NU_CHECK_FLOATING].id
                && i + 1 == tree->count) {
                U32 j = 0;
                while (j < i && !tree->nodes[j]->quantified
                       && (tree->nodes[j]->kind == NU_SEQUENCE
                           || tree->nodes[j]->kind == NU_CHOICE)
                       && tree->nodes[j]->after == tree->count)
                    j++;
                if (j == i)
                    return i;
            }
            return iirex_word_start_class(tree, node, widths[i].body.max)
                 ? i : tree->count;
        }
        /* The emitted class resolves deferred properties itself. Only
         * a synthetic start class needs their members at compile time. */
        if (node->kind == NU_POSIX || node->kind == NU_LINEBREAK
            || node->kind == NU_BOUNDARY || node->kind == NU_SET)
            return i;
    }

    /* The scan stops at the test of a property that is not defined yet, as it
     * can die. If nothing comes before it, every start runs it anyway. */
    const U32 late = tree->search.prefix_end;
    if (late < tree->count && iirex_is_late_set(tree, tree->nodes[late])
        && pos[late].required)
    {
        for (U32 i = 0; i < late; i++) {
            const iirex_node *node = tree->nodes[i];
            if (node->after <= late
                || (node->kind != NU_SEQUENCE && node->kind != NU_CHOICE
                    && node->kind != NU_CAPTURE && node->kind != NU_ATOMIC))
                return tree->count;
        }
        return late;
    }
    return tree->count;
}

/* A cut can prevent a later start from matching. ACCEPT can bypass
 * the rest of a sequence. In either case, required text before the
 * first verb still has to match for execution to reach that verb.
 * Even without a cut, skipping a verb can change $REGERROR.
 *
 * A pattern that a block returns can hold a verb as well, so the prefix ends
 * at the block, or at a call that could lead to one. With 'past_blocks' it
 * goes on behind it. See iirex_text_behind_block() for what that part is
 * good for. */
static U32
S_iirex_search_prefix(const struct iirex_tree *tree, bool has_verbs,
                      const bool *effects, bool past_blocks)
{
    PERL_ARGS_ASSERT_IIREX_SEARCH_PREFIX;

    U32 first_verb = tree->count;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        /* Normal execution skips definitions and zero-count bodies.
         * A call into either still stops the scan at the call site. */
        if (!node->repeat_max
            || (node->kind == NU_CONDITIONAL && IIREX_REF(node).predicate == NU_DEFINE))
        {
            i = node->after - 1;
            continue;
        }
        if (node->kind == NU_VERB && S_iirex_search_effect(tree, node)
            && first_verb == tree->count)
            first_verb = i;
        /* A call can reach a verb or host code outside this sequence.
         * A call without either cannot bypass the text that follows. */
        if (node->kind == NU_CALL && has_verbs
            && (tree->search.has_code || effects[iirex_call_body(tree, node)]))
            return MIN(first_verb, i);
        if (!past_blocks && node->kind == NU_EVAL
            && IIREX_EVAL(node).mode == NU_DYNAMIC_EVAL)
            return MIN(first_verb, i);
    }
    return first_verb;
}

/* A fixed substring can answer the whole match only if the program
 * has no other obligations, including zero-width tests and captures. */
static bool
S_iirex_literal_only(const struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_LITERAL_ONLY;

    const iirex_literal_check *fixed = &tree->search.checks[NU_CHECK_FIXED];
    if (!fixed->id)
        return FALSE;
    const U32 choice = tree->analysis[0].alternatives;
    if (choice) {
        const iirex_choice_plan *plan = &tree->choices[choice];
        return fixed->choice == choice
            && plan->group.words_only && plan->literal_type == EXACT
            && fixed->chars == tree->width.min && tree->width.min == tree->width.max;
    }
    for (U32 i = 2; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        /* Skip only a true zero-count repeat. An inverted range must
         * fail, and the string check cannot report an unset capture. */
        if (IIREX_DISCARD_ZERO_REPEAT(node) && node->kind != NU_CAPTURE)
        {
            i = node->after - 1;
            continue;
        }
        if (node->repeat_min != node->repeat_max)
            return FALSE;
        if (i == 2 && node->kind == NU_ANCHOR
            && ((node->op == SBOL && (tree->search.anchors & PREGf_ANCH_SBOL))
                || (node->op == MBOL && (tree->search.anchors & PREGf_ANCH_MBOL))))
            continue;
        if (node->kind == NU_SEQUENCE
            || ((node->kind == NU_CHOICE || node->kind == NU_ATOMIC)
                && tree->nodes[i + 1]->after == node->after))
            continue;
        /* A byte pattern of exact locale text cannot match a wide
         * character. Keep the locale checks for UTF-8 patterns. */
        if (node->kind != NU_LITERAL
            || (!IS_EXACT_OR_NF(node->op) && (node->op != EXACTL || tree->utf8)))
            return FALSE;
    }
    return tree->search.checks[NU_CHECK_FIXED].chars == tree->width.min;
}

/* A leading unbounded repeat can consume the text between two possible
 * starts. Try only the first start in each run, or each line for dot.
 * Captures around the prefix are safe only if their contents cannot
 * affect the rest of the match. */
static void
S_iirex_plan_runs(struct iirex_tree *tree, bool required_gpos)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_RUNS;

    if (tree->count <= 2 || tree->nodes[1]->after != tree->count)
        return;
    const bool partial = tree->search.prefix_end < tree->count;
    bool repeated_group = false;
    bool captured = false;
    U32 id = 2;
    const iirex_node *first = tree->nodes[id];
    while (first->kind == NU_CAPTURE || first->kind == NU_CHOICE) {
        /* In (\w+:)+ the first iteration can absorb extra word
         * characters without changing where it ends or how often
         * the group repeats. An optional group can bypass the run,
         * and a possessive group can forbid the required retry. */
        if (!first->repeat_min || first->quantifier_mode == NU_POSSESSIVE
            || (partial && first->quantified)
            || tree->nodes[id + 1]->after != first->after
            || first->after == id + 2)
            return;
        if (first->repeat_max > 1)
            repeated_group = true;
        if (first->kind == NU_CAPTURE)
            captured = true;
        id += 2;
        first = tree->nodes[id];
    }
    if (first->repeat_max != REG_INFTY)
        return;
    /* A committed star reaches the same endpoint from every start
     * inside its run. This applies equally to a star written *+ and
     * one the compiler commits. Do not let a later iteration of an
     * enclosing loop move the restart position. */
    if (!first->repeat_min && (first->auto_possessive
                               || first->quantifier_mode == NU_POSSESSIVE)
        && !repeated_group && !partial && !required_gpos
        && !tree->features.references
        /* The emitter only marks a STAR, so each turn takes one
         * character. Its set need only stay fixed for this subject.
         * In /\w*:/d byte and UTF-8 subjects can disagree about a
         * letter, but every start in the run uses the same rules.
         * Leave locale tests and runtime properties alone. */
        && ((first->kind == NU_POSIX && first->op != POSIXL
             && first->op != NPOSIXL)
            || (first->kind == NU_LITERAL && first->op != EXACTL
                && first->op != EXACTFL && first->op != EXACTFLU8)
            || (first->kind == NU_SET
                && (first->auto_possessive || iirex_repeat_rewrite_atom(tree, first))))
        && iirex_can_merge_retries(tree))
        tree->search.skip_run = id;
    if (first->quantifier_mode == NU_POSSESSIVE)
        return;
    /* A greedy run tries its longest match first. Starting one character
     * later tries the same endpoints in the same order, omitting the
     * shortest match. An unlabelled cut can only shorten that list.
     * A label can make the last failed attempt observable. */
    if (partial && (first->repeat_min != 1
                    || first->quantifier_mode != NU_GREEDY
                    || (first->kind != NU_POSIX && first->kind != NU_SET
                        && (first->kind != NU_LITERAL
                            || !iirex_exact_character(tree, first)))))
        return;
    for (U32 i = id + 1; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if ((node->kind == NU_VERB
             && (IIREX_VERB(node) != NU_FAIL || IIREX_LABEL(node)
                 || tree->search.has_code)
             && (!partial || IIREX_LABEL(node) || IIREX_VERB(node) == NU_ACCEPT))
            || node->kind == NU_BACKREF
            || node->kind == NU_CALL || node->kind == NU_CONDITIONAL
            || (node->kind == NU_ANCHOR && node->op == GPOS && !required_gpos)
            || (node->kind == NU_EVAL
                /* An optimistic block has no say in how often it runs, but
                 * code that returns a pattern can read what a group around
                 * the run captured, and that is a backreference. */
                && (!IIREX_EVAL(node).optimistic
                    || (captured && IIREX_EVAL(node).mode == NU_DYNAMIC_EVAL))))
            return;
    }
    /* If .{m,} can reach the suffix from a later start on this line,
     * it can reach it from the first start by consuming the extra
     * characters too. That still satisfies m, even for a lazy repeat.
     * With /s the same argument applies across newlines. */
    U8 dot = first->kind == NU_CLASS ? first->op : 0;
    /* A class spelled out can be a dot too: [\s\S] matches every
     * character and [^\n] every one but a newline. They are emitted
     * as the dot instructions, so plan for them the same way. */
    if (first->kind == NU_SET) {
        const resolved_regclass *set = &tree->classes[IIREX_SET_ID(first)];
        if (set->codepoints && !set->invert && !set->depends && !set->flags
            && !set->posixl && !set->utf8_only && !set->locale_only
            && !set->runtime_defns)
        {
            /* An empty list has no array to look at. */
            const UV len = invlist_len_(set->codepoints);
            const UV *range = len ? invlist_array(set->codepoints) : NULL;
            if (len == 1 && range[0] == 0)
                dot = SANY;
            else if (len == 3 && range[0] == 0 && range[1] == '\n'
                     && range[2] == '\n' + 1)
                dot = REG_ANY;
        }
    }
    /* An attempt before pos() must pass through \G. In /\d+\Gabc/
     * every attempt must do so anyway. The first digit can reach
     * the same pos() as any later digit in the run. Only use the
     * start class here, leaving implicit anchors and fixed words
     * out of the search for a start before pos(). */
    if (required_gpos && (dot || tree->search.start_class != id))
        return;
    if (dot == REG_ANY || dot == SANY) {
        tree->search.anchors |= PREGf_IMPLICIT
            | (dot == REG_ANY ? PREGf_ANCH_MBOL : PREGf_ANCH_SBOL);
    }
    /* A larger positive minimum is also safe for a single character.
     * If a later start could succeed, the earlier one can consume the
     * intervening characters and reach the same continuation. This
     * keeps the run skip when a+a+ becomes a{2,}. */
    else if (first->quantifier_mode == NU_GREEDY && first->repeat_min
             && ((first->kind == NU_LITERAL
                  && (IS_EXACT_OR_NF(first->op)
                      || (first->op == EXACTL && !tree->utf8
                          && IIREX_LITERAL(first).match_length == 1))
                  && tree->search.checks[NU_CHECK_FIXED].id == id)
                 || (tree->search.start_class == id
                     && (first->kind == NU_SET || first->kind == NU_POSIX
                         /* One folded character is a single test too. */
                         || (first->kind == NU_LITERAL
                             && iirex_simple_repeat(tree, first)))))
             && (first->repeat_min == 1
                 || (iirex_repeat_rewrite_atom(tree, first)
                     && iirex_can_merge_retries(tree))))
        tree->search.anchors |= PREGf_SKIP;
}

/* All calls reached from one start position contribute to one union. */
struct iirex_initials {
    SV *chars;
    SV *points;
    U8 *seen;
    U32 posixl;
    U8 posix_seen[POSIX_CC_COUNT];
};

enum { IIREX_INITIAL_POINTS = 64 };

static int
S_compare_initial_points(const void *a, const void *b)
{
    const UV x = *(const UV *)a;
    const UV y = *(const UV *)b;
    return (x > y) - (x < y);
}

/* A filter can admit extra characters, but must never omit a possible
 * first character. Leave complex folds and runtime properties to the executor. */
static bool
S_iirex_add_initial(pTHX_ RExC_state_t *pRExC_state, const iirex_node *node,
                     iirex_initials *initials)
{
    PERL_ARGS_ASSERT_IIREX_ADD_INITIAL;

    const struct iirex_tree *tree = pRExC_state->iirex;
    SV **chars = &initials->chars;
    U32 *posixl = &initials->posixl;
    switch (node->kind) {
        case NU_LITERAL: {
            if (!IIREX_LITERAL(node).match_length)
                return TRUE;
            const U8 *s = (const U8 *)tree->literals + IIREX_OFFSET(node);
            const U8 *end = s + IIREX_LITERAL(node).match_length;
            const UV cp = tree->utf8 ? utf8_to_uv_or_die(s, end, NULL) : *s;
            const bool simple = node->op == EXACTFS;
            if (simple || isEXACTFish(node->op)) {
                if (simple && node->fold_charset == REGEX_LOCALE_CHARSET)
                    return FALSE;
                const bool shares_folds = IIREX_PENDING_FOLD(tree) && !simple;
                /* A subject sharp s can supply the first two folded
                 * characters of s followed by sharp s. The closure of
                 * the first s alone would exclude that start. */
                if (!simple && !shares_folds /* S_iirex_plan_pending_start() adds the rest */
                    && (node->op == EXACTFL || node->op == EXACTFLU8
                        || (node->op == EXACTF && end - s >= 2
                            && iirex_sharp_s_pair(s[0], s[1]))
                        || (tree->utf8 ? is_MULTI_CHAR_FOLD_utf8_safe(s, end)
                                       : is_MULTI_CHAR_FOLD_latin1_safe(s, end))))
                    return FALSE;
                if (!isASCII(cp)) {
                    U8 folded[UTF8_MAXBYTES_CASE + 1];
                    STRLEN len;
                    const UV initial = fold_for_compiling(cp, folded, &len,
                                                   simple ? 0 : FOLD_FLAGS_FULL);
                    /* A contraction across the first two characters can
                     * start outside the first character's fold closure. */
                    if (!shares_folds && (len != UTF8SKIP(folded)
                        || (!simple && is_MULTI_CHAR_FOLD_START_utf8(folded))))
                        return FALSE;
                    U32 first;
                    const U32 *rest;
                    const Size_t count = inverse_folds_(initial, &first, &rest);
                    *chars = add_cp_to_invlist(*chars, cp);
                    *chars = add_cp_to_invlist(*chars, initial);
                    for (Size_t i = 0; i < count; i++)
                        *chars = add_cp_to_invlist(*chars, i ? rest[i-1] : first);
                    /* A byte subject under /d uses the native fold table. */
                    if (cp <= U8_MAX && (node->op == EXACTF || (simple
                        && node->fold_charset == REGEX_DEPENDS_CHARSET)))
                        *chars = add_cp_to_invlist(*chars, PL_fold[(U8)cp]);
                    return TRUE;
                }
                *chars = add_cp_to_invlist(*chars, toUPPER_A(cp));
                *chars = add_cp_to_invlist(*chars, toLOWER_A(cp));
                if (HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(cp))
                    add_above_Latin1_folds(pRExC_state, (U8)cp, chars);
            }
            /* Buffer only plain literals. The fold closure above can
             * contribute more than one character per literal. */
            else if (tree->features.literals >= IIREX_INITIAL_POINTS) {
                if (!initials->points) {
                    initials->points = newSV(IIREX_INITIAL_POINTS * sizeof(UV));
                    SvPOK_on(initials->points);
                    SAVEFREESV(initials->points);
                }
                sv_catpvn(initials->points, (const char *)&cp, sizeof(cp));
            }
            else
                *chars = add_cp_to_invlist(*chars, cp);
            return TRUE;
        }
        case NU_SET: {
            const resolved_regclass *set = &tree->classes[IIREX_SET_ID(node)];
            /* Outside /d the same bit requests a warning. */
            const U8 byte_only = set->depends
                ? ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared : 0;
            if (set->runtime_defns || set->locale_only
                || (set->flags & ~(ANYOF_MATCHES_POSIXL | byte_only))
                || !set->codepoints)
                return FALSE;
            if (set->invert) {
                if (set->posixl)
                    return FALSE;
                /* Ignore exclusions that depend on the target encoding.
                 * Only unconditional exclusions are safe in both cases. */
                invlist_union_maybe_complement_2nd_(*chars, set->codepoints,
                                                     TRUE, chars);
                return TRUE;
            }
            if (set->posixl) {
                /* As for a bare POSIXL, the locale decides membership
                 * in the byte range when the pattern runs. */
                *posixl |= set->posixl;
                invlist_union_(*chars, PL_AboveLatin1, chars);
            }
            invlist_union_(*chars, set->codepoints, chars);
            if (set->flags & byte_only)
                invlist_union_(*chars, PL_UpperLatin1, chars);
            if (set->utf8_only)
                invlist_union_(*chars, set->utf8_only, chars);
            return TRUE;
        }
        case NU_POSIX:
            if (node->op == POSIXL || node->op == NPOSIXL) {
                POSIXL_SET(*posixl, classnum_to_namedclass(IIREX_POSIX_ID(node))
                                      + (node->op == NPOSIXL));
                invlist_union_(*chars, PL_AboveLatin1, chars);
            }
            else if (node->op == NPOSIXA || node->op == NPOSIXD)
                invlist_union_maybe_complement_2nd_(*chars,
                    PL_Posix_ptrs[IIREX_POSIX_ID(node)], TRUE, chars);
            else if (node->op == NPOSIXU)
                invlist_union_maybe_complement_2nd_(*chars,
                    PL_XPosix_ptrs[IIREX_POSIX_ID(node)], TRUE, chars);
            else if (node->op == POSIXA)
                invlist_union_(*chars, PL_Posix_ptrs[IIREX_POSIX_ID(node)], chars);
            else if (node->op == POSIXU || node->op == POSIXD)
                invlist_union_(*chars, PL_XPosix_ptrs[IIREX_POSIX_ID(node)], chars);
            else
                return FALSE;
            return TRUE;
        case NU_LINEBREAK:
            invlist_union_(*chars, PL_XPosix_ptrs[CC_VERTSPACE_], chars);
            return TRUE;
        case NU_FOLD_CLASS_RUN: {
            const iirex_fold_class_step *steps = IIREX_FOLD_CLASS_RUN(node).steps;
            const resolved_regclass *base = &tree->classes[steps[0].base];
            invlist_union_maybe_complement_2nd_(*chars, base->codepoints,
                                                base->invert, chars);
            if (!base->invert && base->utf8_only)
                invlist_union_(*chars, base->utf8_only, chars);
            if (steps[0].two)
                invlist_union_(*chars, steps[0].two, chars);
            if (steps[0].three)
                invlist_union_(*chars, steps[0].three, chars);
            return TRUE;
        }
        case NU_CODEPOINT: {
            const UV cp = IIREX_TEXT(node).codepoint;
            *chars = add_cp_to_invlist(*chars, cp);
            if (node->op == FOLDCHAR) {
                /* The class arm also takes the single-letter case forms.
                 * The Unicode inverse table is a superset under /aa. */
                U8 folded[UTF8_MAXBYTES_CASE + 1];
                STRLEN bytes;
                const UV letter = fold_for_compiling(cp, folded, &bytes, FOLD_FLAGS_FULL);
                U32 first;
                const U32 *rest;
                const Size_t count = inverse_folds_(letter, &first, &rest);
                for (Size_t i = 0; i < count; i++)
                    *chars = add_cp_to_invlist(*chars, i ? rest[i - 1] : first);
            }
            return TRUE;
        }
        case NU_SEQUENCE:
        case NU_CHOICE:
        case NU_RESET:
        case NU_CAPTURE:
        case NU_ATOMIC:
        case NU_SCRIPT_RUN:
        case NU_ANCHOR:
        case NU_BOUNDARY:
            return TRUE;
        case NU_VERB:
            return !S_iirex_search_effect(tree, node);
        default:
            return FALSE;
    }
}

/* How many calls deep to follow when looking for the characters that
 * can start a match. A chain of calls is followed by C recursion, so
 * this bounds the stack. */
#define IIREX_INITIAL_CALL_DEPTH 32

/* Beyond this many disjoint ranges, collect the next starts separately.
 * The minimum batch size also bounds the number of temporary lists when
 * a single Unicode property already exceeds the range limit. */
enum { IIREX_INITIAL_RANGES = 256, IIREX_INITIAL_BATCH = 64 };

/* Collect the characters that can start the body of root. Every
 * arm starts at its parent's offset. In a sequence the minimum stays at
 * that offset through every optional prefix and the first required
 * atom. Returns false when some path cannot be described, and the
 * whole collection is then abandoned.
 *
 * initials->seen records the groups entered through a call, by node: 1 while a
 * group is being collected and 2 once it has given its characters. It
 * is allocated at the first call, so a pattern without calls pays
 * nothing for it. */
static bool
S_iirex_add_initials(pTHX_ RExC_state_t *pRExC_state,
                     const iirex_position *pos, U32 root,
                     iirex_initials *initials, unsigned depth)
{
    PERL_ARGS_ASSERT_IIREX_ADD_INITIALS;

    const struct iirex_tree *tree = pRExC_state->iirex;
    SV **pending = NULL;
    U32 batches = 0, items = 0;
    U8 **seen = &initials->seen;
    SV **chars = &initials->chars;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    for (U32 i = root + 1; i < tree->nodes[root]->after; ) {
        const iirex_node *node = tree->nodes[i];
        if (pos[i].offset.min != pos[root].offset.min
            || !node->repeat_max || node->kind == NU_ASSERTION
            || (node->kind == NU_CONDITIONAL && IIREX_REF(node).predicate == NU_DEFINE))
        {
            i = node->after;
            continue;
        }
        /* A Unicode property can contribute hundreds of ranges. In
         * \w?\d?\w?... each distinct test need enter the union only
         * once. The opcode distinguishes complements and character
         * set rules, so for example /a and /u keep separate bits. */
        if (node->kind == NU_POSIX) {
            const U8 cls = IIREX_POSIX_ID(node);
            assert(cls < POSIX_CC_COUNT && inRANGE(node->op, POSIXD, NPOSIXA));
            const U8 bit = (U8)(1U << (node->op - POSIXD));
            if (initials->posix_seen[cls] & bit) {
                i++;
                continue;
            }
            initials->posix_seen[cls] |= bit;
        }
        /* A subroutine enters the capture body without applying the
         * definition's repeat, so whatever can start the body can
         * start the call. The body is elsewhere in the pattern: its
         * nodes are measured from where the group starts.
         *
         * One finished visit to a group is enough, however many calls
         * reach it: another would add the same characters, and
         * without this the work grows with the number of routes
         * through the calls.
         *
         * A call back into a group that is still being collected is
         * a recursion that consumes nothing first. Give no answer
         * then. In (?1)x((?1)a|b) only "b" can start a match, but a
         * filter on that would skip the attempts that die with
         * "Infinite recursion in regex". */
        if (node->kind == NU_CALL && IIREX_REF(node).target) {
            const U32 group = tree->captures[IIREX_REF(node).target].node;
            if (!*seen) {
                Newxz(*seen, tree->count, U8);
                SAVEFREEPV(*seen);
            }
            if ((*seen)[group] != 2) {
                if ((*seen)[group] || depth >= IIREX_INITIAL_CALL_DEPTH) {
                    DEBUG_OPTIMISE_MORE_r(re_printf(
                        "  call #%u prevents a complete start class\n",
                        (unsigned)i));
                    return FALSE;
                }
                (*seen)[group] = 1;
                if (!iirex_add_initials(pRExC_state, pos, group, initials,
                                        depth + 1))
                    return FALSE;
                (*seen)[group] = 2;
            }
        }
        else if (!iirex_add_initial(pRExC_state, node, initials)) {
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  #%u %s prevents a complete start class\n",
                (unsigned)i, iirex_kind_name(node->kind)));
            return FALSE;
        }
        /* Adding one class at a time to a growing list of disjoint
         * ranges copies the first range once per class. Once the list
         * gets large, merge batches in pairs instead. Bit k of batches
         * means pending[k] holds the union of 2**k completed batches.
         * A single large property need not start a batch of its own. */
        if (++items >= IIREX_INITIAL_BATCH
            && invlist_len_(*chars) > 2 * IIREX_INITIAL_RANGES
            && i + 1 < tree->nodes[root]->after)
        {
            if (!pending) {
                Newx(pending, 32, SV *);  /* one slot per bit of batches */
                SAVEFREEPV(pending);
            }
            U32 level = 0;
            for (U32 n = batches; n & 1; n >>= 1) {
                SV *older = pending[level++];
                invlist_union_(older, *chars, &older);
                *chars = older;
            }
            pending[level] = *chars;
            batches++;
            items = 0;
            *chars = new_invlist_(4);
            SAVEFREESV(*chars);
        }
        DEBUG_OPTIMISE_MORE_r({
            if (node->after == i + 1 && !tree->analysis[i].empty_body)
                re_printf("  #%u %s contributes possible first characters\n",
                          (unsigned)i, iirex_kind_name(node->kind));
        });
        i++;
    }
    /* Always merge into the older list. The oldest is the caller's
     * result, the only one that survives the collection scope. */
    for (U32 level = 0; batches; batches >>= 1, level++) {
        if (batches & 1) {
            invlist_union_(pending[level], *chars, &pending[level]);
            *chars = pending[level];
        }
    }
    return TRUE;
}

static SV *
S_iirex_merge_initials(pTHX_ SV *chars, SV *buf)
{
    PERL_ARGS_ASSERT_IIREX_MERGE_INITIALS;

    /* Merge the points directly into the sorted class ranges. Skip
     * points inside a range, so even thousands of optional literals
     * covered by \w never become a separate inversion list. */
    UV *points = (UV *)SvPVX(buf);
    const Size_t count = SvCUR(buf) / sizeof(UV);

    /* Generated patterns often enumerate characters in order. */
    Size_t k = 1;
    while (k < count && points[k - 1] <= points[k])
        k++;
    if (k < count) {
        k = 1;
        while (k < count && points[k - 1] >= points[k])
            k++;
        if (k == count) {
            for (Size_t j = 0; j < count / 2; j++) {
                const UV tmp = points[j];
                points[j] = points[count - 1 - j];
                points[count - 1 - j] = tmp;
            }
        }
        else
            qsort(points, count, sizeof(UV), S_compare_initial_points);
    }

    const UV len = invlist_len_(chars);
    const UV *ranges = len ? invlist_array(chars) : NULL;
    if (len && len <= 2 && ranges[0] <= points[0]
        && (len == 1 || points[count - 1] < ranges[1]))
        return chars;
    if (len)
        chars = sv_2mortal(new_invlist_(len));
    Size_t p = 0;
    UV i = 0;
    while (p < count || i < len) {
        UV lo, hi;
        if (i < len && (p == count || ranges[i] <= points[p])) {
            lo = ranges[i];
            hi = i + 1 < len ? ranges[i + 1] - 1 : UV_MAX;
            i += 2;
        }
        else
            lo = hi = points[p];
        chars = add_range_to_invlist_(chars, lo, hi);
        while (p < count && points[p] <= hi)
            p++;
    }
    return chars;
}

/* The characters that can start the body of root, or NULL when they
 * are unknown or there are none. Collect this union separately for
 * the pattern and each lookahead. */
static SV *
S_iirex_collect_initials(pTHX_ RExC_state_t *pRExC_state,
                         const iirex_position *pos, U32 root, U32 *posixl)
{
    PERL_ARGS_ASSERT_IIREX_COLLECT_INITIALS;

    iirex_initials initial = { .chars = sv_2mortal(new_invlist_(4)) };
    /* Release the record of visited groups as soon as this collection
     * is over. A pattern can have a collection for each of thousands
     * of lookaheads, and the records would otherwise all live until
     * planning ends. The set itself is mortal and outlives the scope. */
    ENTER;
    const bool known = iirex_add_initials(pRExC_state, pos, root, &initial, 0);
    SV *chars = initial.chars;
    *posixl = initial.posixl;
    if (known && initial.points)
        chars = iirex_merge_initials(chars, initial.points);
    LEAVE;
    return known && invlist_len_(chars) ? chars : NULL;
}

/* A start class may only skip a start at which nothing with an effect
 * of its own would have run. A verb can end the search or leave its
 * name in $REGERROR from an attempt that fails, and a code block does
 * whatever it does. In /A(*:x)B|C(*COMMIT)D/ both verbs come after a
 * character has matched, so a start that is neither 'A' nor 'C' never
 * reaches them and is safe to skip. In /(*COMMIT)a/ the verb runs at
 * every start.
 *
 * Return true if a verb or a code block can run in the body of root
 * before the body consumes its first character. A lookaround at the
 * start runs before that character whatever it holds:
 * /(?=[ax](*COMMIT))abc/ reaches its verb on "x", which cannot start
 * a match. A definition or a group counted zero times runs only
 * through a call. A call at the start is followed into the group it
 * names, a few levels deep, so /(?(DEFINE)(a(*COMMIT)))(?1)b/ is known
 * to need its 'a' first.
 *
 * Every route through the calls is walked, and groups that each open
 * with several calls multiply the routes. *budget counts the nodes
 * still to be looked at across the whole walk. When it runs out the
 * answer is true, which only costs the start class. */
static bool
S_iirex_acts_at_start(const struct iirex_tree *tree, const iirex_position *pos,
                      U32 root, unsigned depth, U32 *budget)
{
    PERL_ARGS_ASSERT_IIREX_ACTS_AT_START;

    for (U32 i = root + 1; i < tree->nodes[root]->after; i++) {
        const iirex_node *node = tree->nodes[i];
        if (!*budget)
            return true;
        --*budget;
        if (!node->repeat_max
            || (node->kind == NU_CONDITIONAL
                && IIREX_REF(node).predicate == NU_DEFINE))
        {
            i = node->after - 1;
            continue;
        }
        if (pos[i].offset.min != pos[root].offset.min)
            continue;
        if (S_iirex_search_effect(tree, node))
            return true;
        if (node->kind == NU_CALL) {
            const U32 target = IIREX_REF(node).target;
            if (!target || depth >= 4
                || iirex_acts_at_start(tree, pos, tree->captures[target].node,
                                       depth + 1, budget))
                return true;
        }
        if (node->kind == NU_ASSERTION) {
            /* The whole body is read, so the whole body is charged. */
            const U32 body = node->after - i - 1;
            if (body > *budget)
                return true;
            *budget -= body;
            for (U32 j = i + 1; j < node->after; j++) {
                const iirex_node *inner = tree->nodes[j];
                if (inner->kind == NU_CALL || S_iirex_search_effect(tree, inner))
                    return true;
            }
            i = node->after - 1;
        }
    }
    return false;
}

/* Whether a start that cannot match has to be tried all the same. An
 * optimistic block counts when it returns a pattern, since that can have
 * a verb. */
static bool
S_iirex_needs_all_starts(const RExC_state_t *pRExC_state,
                         const iirex_position *pos)
{
    const struct iirex_tree * const tree = pRExC_state->iirex;

    if (!(RExC_seen & NU_SEEN_VERB_OR_CODE)
        && !(RExC_rx->intflags & PREGf_DYNAMIC_EVAL))
        return false;
    U32 budget = 2 * tree->count;
    return iirex_acts_at_start(tree, pos, 0, 0, &budget);
}

/* Prefer an existing start test when it suffices. Otherwise combine
 * the possible initial characters of consuming paths with restrictions
 * from lookaheads. Alternatives add possibilities. Independent tests
 * at the same position can only narrow them. With a verb or a code
 * block in the pattern this is done only when none of them can run
 * before the first character. */
static void
S_iirex_plan_initials(pTHX_ RExC_state_t *pRExC_state, const iirex_position *pos,
                      const iirex_width_entry *widths)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_INITIALS;

    struct iirex_tree *tree = pRExC_state->iirex;
    iirex_search_plan *plan = &tree->search;
    if ((plan->anchors & (PREGf_IMPLICIT | PREGf_SKIP))
        || (plan->checks[NU_CHECK_FIXED].id
            && !plan->checks[NU_CHECK_FIXED].offset.min)
        || plan->dies_at_start)
        return;
    if (S_iirex_needs_all_starts(pRExC_state, pos))
        return;

    /* A required, nonempty lookahead at offset zero must agree with the
     * consuming path on the first character. A nullable assertion can
     * succeed without testing that character at all. */
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    SV *constraint = NULL;
    for (U32 i = 1; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (node->kind != NU_ASSERTION || IIREX_ASSERTION(node) != NU_POSITIVE_LOOKAHEAD
            || !pos[i].required || pos[i].offset.max || !widths[i].body.min)
            continue;
        U32 locale = 0;
        SV *chars = iirex_collect_initials(pRExC_state, pos, i, &locale);
        if (!chars || locale)
            continue;
        if (constraint)
            invlist_intersection_(constraint, chars, &constraint);
        else
            constraint = chars;
        DEBUG_OPTIMISE_r(re_printf("  lookahead #%u restricts the start class\n",
                                   (unsigned)i));
    }
    /* A zero-width match can occur at the end of the subject. Only
     * a mandatory lookahead that needs a character rules that out.
     * Optional consuming paths cannot narrow its set of starts. */
    if (!tree->width.min) {
        if (constraint && plan->start_class == tree->count)
            plan->initial_chars = constraint;
        return;
    }
    if (plan->start_class < tree->count) {
        const iirex_node *first = tree->nodes[plan->start_class];
        /* A lookahead may be expensive at every boundary. If the rest of
         * the pattern needs a first character, search for it and let the
         * executor check the boundary at each candidate. */
        if (first->kind == NU_BOUNDARY && !tree->search.has_code
            && !tree->features.calls && !tree->features.late_sets
            && !RExC_contains_locale
            && !(RExC_seen & (REG_GPOS_SEEN | REG_VERBARG_SEEN)))
        {
            bool lookahead = FALSE;
            for (U32 i = 1; i < plan->start_class; i++) {
                const iirex_node *node = tree->nodes[i];
                if (node->kind == NU_ASSERTION && pos[i].required
                    && !pos[i].offset.max
                    && (IIREX_ASSERTION(node) == NU_POSITIVE_LOOKAHEAD
                        || IIREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD))
                {
                    lookahead = TRUE;
                    break;
                }
            }
            if (lookahead) {
                U32 posixl = 0;
                SV *chars = iirex_collect_initials(pRExC_state, pos, 0, &posixl);
                if (chars && !posixl) {
                    if (constraint)
                        invlist_intersection_(chars, constraint, &chars);
                    plan->start_class = tree->count;
                    plan->initial_chars = chars;
                    return;
                }
            }
        }
        /* A trie can extract the common prefix as an EXACT. In that
         * layout there is no automaton at the start of the program. */
        const U32 choice = tree->analysis[plan->start_class].alternatives;
        if (choice && tree->choices[choice].prefix_chars)
            plan->start_class = tree->count;
        /* With one candidate start there is nothing to search for. A class
         * rejects the subject by its first byte, and a letter with a
         * partner outside ASCII needs one that is not a mask. */
        else if (first->kind == NU_LITERAL && first->op == EXACTFS
                 && (plan->anchors & (PREGf_ANCH_SBOL | PREGf_ANCH_MBOL
                                      | PREGf_ANCH_GPOS)) == PREGf_ANCH_SBOL)
        {
            const U8 *text = (const U8 *)tree->literals + IIREX_OFFSET(first);
            if (tree->utf8
                || !S_simple_fold_ascii_scan((regex_charset)first->fold_charset, text,
                                             text + IIREX_LITERAL(first).match_length))
                plan->start_class = tree->count;
            else
                return;
        }
        else if (choice
                 && (tree->choices[choice].method == NU_WORD_TRIE
                     || tree->choices[choice].method == NU_JUMP_TRIE)
                 && tree->choices[choice].literal_type == EXACTFU
                 && !tree->choices[choice].group.nested)
        {
            /* In /(?i)(ab|a)b*c/ every 'a' or 'A' already matches
             * the shorter word. Search for that character and let the
             * trie decide which word wins at each candidate. */
            const iirex_alternatives *group = &tree->choices[choice].group;
            const U8 initial = UCHARAT(tree->literals
                                + IIREX_OFFSET(tree->nodes[group->first + 1]));
            bool single = FALSE;
            for (U32 i = group->first; i < group->after; i = tree->nodes[i]->after) {
                const iirex_node *word = tree->nodes[i + 1];
                if (UCHARAT(tree->literals + IIREX_OFFSET(word)) != initial)
                    return;
                if (IIREX_LITERAL(word).match_length == 1)
                    single = TRUE;
            }
            if (!single)
                return;
            U32 locale = 0;
            SV *set = iirex_collect_initials(pRExC_state, pos, 0, &locale);
            struct regnode_1 mask;
            if (set && !locale && optimize_invariant_class(set, (regnode *)&mask) != END) {
                plan->start_class = tree->count;
                plan->initial_chars = set;
            }
            return;
        }
        else if (!constraint || (first->kind != NU_SET && first->kind != NU_POSIX)) {
            /* The emitter prefers a plain class to the automaton
             * when the pattern can only match at the start. */
            if (choice && (tree->choices[choice].method == NU_WORD_TRIE
                           || tree->choices[choice].method == NU_JUMP_TRIE)
                && (plan->anchors & (PREGf_ANCH_SBOL | PREGf_ANCH_MBOL
                                     | PREGf_ANCH_GPOS)) == PREGf_ANCH_SBOL)
            {
                U32 locale = 0;
                SV *set = iirex_collect_initials(pRExC_state, pos, 0, &locale);
                if (set && !locale)
                    plan->trie_first_chars = set;
            }
            return;
        }
    }
    U32 posixl = 0;
    SV *chars = iirex_collect_initials(pRExC_state, pos, 0, &posixl);
    if (constraint && !posixl) {
        if (chars)
            invlist_intersection_(chars, constraint, &chars);
        else
            chars = constraint;
        plan->start_class = tree->count;
    }
    if (chars) {
        plan->initial_chars = chars;
        plan->initial_posixl = posixl;
    }
}

/* Find how far an attempt can get while all that it can do is fail. An
 * anchor beyond that does not make up for leaving out a start. An ACCEPT can
 * end the match in front of the anchor. A (*COMMIT) or a (*SKIP) can end the
 * search or move it on, a name can end up in $REGERROR, and a pattern built
 * at run time can hold any of these. A (*PRUNE) or a (*THEN) without a name
 * only ends an attempt that the anchor would end too. A call stops the scan
 * if there is anything that it could lead to. */
static U32
S_iirex_pending_prefix(const struct iirex_tree *tree)
{
    U32 prefix = tree->count;
    U32 call = tree->count;
    U32 skipped = 0;            /* The end of a part that only a call runs */
    bool acts = false;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (!node->repeat_max
            || (node->kind == NU_CONDITIONAL
                && IIREX_REF(node).predicate == NU_DEFINE))
            skipped = MAX(skipped, node->after);
        if (node->kind == NU_VERB
            ? (IIREX_LABEL(node) || IIREX_VERB(node) == NU_ACCEPT
               || IIREX_VERB(node) == NU_COMMIT || IIREX_VERB(node) == NU_SKIP)
            : (node->kind == NU_EVAL
               && IIREX_EVAL(node).mode == NU_DYNAMIC_EVAL))
        {
            acts = true;
            if (i >= skipped)
                prefix = MIN(prefix, i);
        }
        else if (node->kind == NU_CALL && i >= skipped)
            call = MIN(call, i);
    }
    return acts ? MIN(prefix, call) : prefix;
}

/* Require text in a program in which a fold can cross an edge. The matcher
 * lets no literal without /ii begin or end inside a fold, so its text stands
 * in the subject as it is. The same is true of the characters of a folded
 * literal that are in no fold at all.
 *
 * Where such a text is, is not known. In \A(?ii:(?:s|ss)*)[^z]c a sharp s
 * takes two of the letters in front of the 'c'. Nor is it known how much has
 * to come behind it. So the matcher only looks if the text is there, and does
 * not try a start behind its last place.
 *
 * 'dying' is the first node that can end the match with an error. */
static void
S_iirex_plan_pending_text(pTHX_ const RExC_state_t *pRExC_state,
                        const iirex_width_entry *widths,
                        const iirex_position *positions, U32 dying)
{
    struct iirex_tree *tree = pRExC_state->iirex;
    iirex_search_plan *plan = &tree->search;
    if (plan->has_code)
        return;

    ENTER;
    const bool has_verbs = cBOOL(RExC_seen & REG_VERBARG_SEEN);
    const bool calls = cBOOL(RExC_seen & REG_RECURSE_SEEN);
    bool none = false;
    bool *effects = &none;
    if (has_verbs || calls) {
        Newxz(effects, tree->count, bool);
        SAVEFREEPV(effects);
        S_iirex_reachable_effects(aTHX_ tree, effects);
    }
    U32 end = iirex_search_prefix(tree, has_verbs, effects, false);
    /* A call that can reach a verb can have text in front of it. */
    const U32 calls_end = MIN(end + (end < tree->count && tree->nodes[end]->kind == NU_CALL),
                              dying);
    end = MIN(end, dying);

    iirex_choose_literals(tree, positions, widths, 0, end, plan->checks);
    iirex_fold_checks(tree, positions, 0, end, plan->checks);
    if (end == tree->count && !(RExC_seen & NU_SEEN_VERB_OR_CODE)) {
        /* These only take text outside of folds. */
        iirex_shared_words(tree, positions, widths, !(RExC_seen & REG_GPOS_SEEN));
        if (tree->used)
            iirex_word_runs(tree, positions, widths, false);
    }
    if (calls)
        iirex_called_text(tree, widths, effects, calls_end);

    /* Offer them again without their places. Of two with the same length take
     * the one that the pattern has last. A subject that is given up late often
     * has the text of a loop, but not the text behind it. */
    iirex_literal_check texts[NU_CHECK_TEXTS];
    Copy(plan->checks, texts, NU_CHECK_TEXTS, iirex_literal_check);
    Zero(plan->checks, NU_CHECK_TEXTS, iirex_literal_check);
    for (unsigned left = NU_CHECK_TEXTS; left--; ) {
        iirex_literal_check *last = texts;
        for (unsigned i = 1; i < NU_CHECK_TEXTS; i++) {
            if (texts[i].chars
                && (!last->chars || texts[i].offset.min > last->offset.min))
                last = &texts[i];
        }
        iirex_literal_check text = *last;
        last->chars = 0;
        text.offset.min = 0;
        text.offset.max = OPTIMIZE_INFTY;
        iirex_offer_check(tree, plan->checks, &text, NU_TIE_FIRST);
    }

    iirex_literal_check * const floating = &plan->checks[NU_CHECK_FLOATING];
    if (floating->chars) {
        /* The least length counts three letters as one character. But no
         * match is shorter than this text. */
        tree->width.min = MAX(tree->width.min, floating->chars);
        /* Ask for no characters behind it. */
        floating->latest_min = tree->width.min;
    }
    LEAVE;
}

/* The start class of a program in which a fold can cross an edge. A match
 * starts with a whole character, so that character is a case form of a
 * first letter or has a longer fold that begins with one. The rest of its
 * fold may belong to another piece, or to nothing, so do not look at it. */
static void
S_iirex_plan_pending_start(pTHX_ RExC_state_t *pRExC_state,
                         const iirex_width_entry *widths)
{
    struct iirex_tree *tree = pRExC_state->iirex;

    ENTER;
    iirex_position *positions;
    Newxz(positions, tree->count, iirex_position);
    SAVEFREEPV(positions);
    iirex_positions(tree, widths, NULL, positions);
    const bool has_gpos = cBOOL(RExC_seen & REG_GPOS_SEEN);
    tree->search.prefix_end = tree->count;
    S_iirex_plan_start_min(aTHX_ pRExC_state, positions);
    const U32 dying = tree->search.prefix_end;
    tree->search.prefix_end = MIN(dying, S_iirex_pending_prefix(tree));
    /* A fold can shorten a prefix. It cannot move an anchor whose
     * maximum prefix width is zero away from the match start. */
    tree->search.anchors = iirex_start_anchors(tree, positions,
                                               tree->search.prefix_end);
    if (has_gpos) {
        const bool cuts = RExC_cuts.seen_cut && RExC_text_before_gpos;
        const bool plain_gpos = iirex_plan_gpos(tree, positions, cuts);
        if (!plain_gpos
            && (tree->search.gofs || (tree->search.anchors & PREGf_GPOS_FLOAT)))
        {
            LEAVE;
            return;
        }
    }
    U32 posixl = 0;
    SV *chars = tree->width.min && !tree->search.dies_at_start
              && !S_iirex_needs_all_starts(pRExC_state, positions)
              ? iirex_collect_initials(pRExC_state, positions, 0, &posixl) : NULL;
    if (chars && !posixl) {
        const UV * const ranges = invlist_array(PL_HasMultiCharFold);
        const UV len = invlist_len_(PL_HasMultiCharFold);
        SV *extra = sv_2mortal(new_invlist_(16));
        for (UV i = 0; i + 1 < len; i += 2) {
            for (UV cp = ranges[i]; cp < ranges[i + 1]; cp++) {
                U8 folded[UTF8_MAXBYTES_CASE + 1];
                STRLEN bytes;
                const UV first = fold_for_compiling(cp, folded, &bytes, FOLD_FLAGS_FULL);
                if (invlist_contains_cp_(chars, first)
                    || (tree->pending_fold_aa
                        && invlist_contains_cp_(chars, fold_for_compiling(
                               cp, folded, &bytes, FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII))))
                    extra = add_cp_to_invlist(extra, cp);
            }
        }
        invlist_union_(chars, extra, &chars);
        tree->search.initial_chars = chars;
    }
    S_iirex_plan_pending_text(aTHX_ pRExC_state, widths, positions, dying);
    LEAVE;
}

/* At the start of the string, a successful fixed check sends the
 * executor straight into the program. In /^(a+b?)+c$/ that lets one
 * 'a' bypass the check for a final 'c'. Prefer the tail when the fixed
 * word lies inside nested unbounded repeats. A miss there can otherwise
 * cost a retry for every way of splitting the run. */
#ifndef IIREX_OPTIMIZE_REPEAT_TAIL
#  define IIREX_OPTIMIZE_REPEAT_TAIL 1
#endif

static void
S_iirex_prefer_tail(pTHX_ struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_PREFER_TAIL;

    iirex_literal_check *fixed = &tree->search.checks[NU_CHECK_FIXED];
    const iirex_literal_check *tail = &tree->search.checks[NU_CHECK_FLOATING];
    if (!(tree->search.anchors & PREGf_ANCH_SBOL)
        || !fixed->id || fixed->tail || !tail->tail || !tail->chars
        || tail->offset.min > tree->width.min
        || tail->chars > tree->width.min - tail->offset.min)
        return;

    unsigned repeats = 0;
    for (U32 i = fixed->id; i; i = tree->nodes[i]->parent) {
        const iirex_node *node = tree->nodes[i];
        if (node->repeat_max == REG_INFTY && ++repeats == 2) {
            DECLARE_AND_GET_RE_DEBUG_FLAGS;
            DEBUG_OPTIMISE_MORE_r(re_printf(
                "  prefer tail #%u over fixed #%u inside nested repeats\n",
                (unsigned)tail->id, (unsigned)fixed->id));
            Zero(fixed, 1, iirex_literal_check);
            return;
        }
    }
}

/* Turn a required word into an end check when its last copy must
 * meet the anchor. Follow the single path down to a literal, counting
 * the mandatory copies. Together they must account for the entire word.
 * Prefer the floating word. If there is none, try a copy of the fixed
 * word so the original still checks the first occurrence. */
static void
S_iirex_promote_group_tail(struct iirex_tree *tree,
                           const iirex_position *positions,
                           const iirex_width_entry *widths)
{
    PERL_ARGS_ASSERT_IIREX_PROMOTE_GROUP_TAIL;

    iirex_literal_check * const check = &tree->search.checks[NU_CHECK_FLOATING];
    const iirex_literal_check * const fixed = &tree->search.checks[NU_CHECK_FIXED];
    const iirex_literal_check * const from = check->id ? check : fixed;
    if (!from->id || from->tail || from->skip || from->choice)
        return;

    U32 id = from->id;
    SSize_t copies = 1;
    for (;;) {
        if (!positions[id].last_tail)
            return;
        const iirex_node *node = tree->nodes[id];
        copies *= node->repeat_min;
        if (node->kind == NU_LITERAL)
            break;
        /* One child, or one arm holding one child. */
        if (id + 1 >= node->after || tree->nodes[id + 1]->after != node->after)
            return;
        id++;
    }
    if (widths[id].body.min != widths[id].body.max
        || from->chars != widths[id].body.min * copies)
        return;

    if (from == fixed)
        *check = *fixed;
    /* In (?:a?b)+$ the first b is at offset 0 or 1. The last b can be
     * anywhere, but must meet the anchor. Never carry the first copy's
     * upper bound over to the end check. */
    if (from == fixed || positions[id].unbounded_tail)
        check->offset.max = OPTIMIZE_INFTY;
    /* The matcher uses the least offset to work out how far the word
     * is from the end of a match. Give it the offset of the last copy
     * in the shortest match. That copy ends at the anchor, which can
     * precede the end of the match when a newline is matched after it,
     * as in b+\Z\s. An anchor under a repeat has no single offset. */
    const U32 anchor = positions[id].tail_anchor;
    bool placed = check->offset.max == OPTIMIZE_INFTY
        && positions[anchor].offset.min >= check->chars;
    for (U32 n = anchor; placed && n; n = tree->nodes[n]->parent) {
        placed = tree->nodes[n]->repeat_min == 1
              && tree->nodes[n]->repeat_max == 1;
    }
    if (placed) {
        check->offset.min = positions[anchor].offset.min
                          - check->chars;
        check->tail = TRUE;
    }
    else if (from == fixed)
        Zero(check, 1, iirex_literal_check);
}

/* The matcher assumes that a floating word never starts before the
 * fixed one. Shared columns of a choice can break that assumption.
 * In \d(?:xfoo|yyfoo)\d both arms have an "o" at 4, but "foo" can
 * start at 2. Raising its least offset would miss "1xfoo2", so keep
 * the longer word, preferring the fixed word on a tie. */
static void
S_iirex_order_checks(iirex_literal_check *checks)
{
    PERL_ARGS_ASSERT_IIREX_ORDER_CHECKS;

    iirex_literal_check * const fixed = &checks[NU_CHECK_FIXED];
    iirex_literal_check * const floating = &checks[NU_CHECK_FLOATING];
    if (fixed->id && floating->id && floating->offset.min < fixed->offset.min)
        Zero(floating->chars > fixed->chars ? fixed : floating,
             1, iirex_literal_check);
}

/* Let the spare text take the place of a floating one that would be left out,
 * or that says nothing beside the fixed one. Call this when the fixed text is
 * known, as only that decides it. */
static void
S_iirex_use_spare_check(pTHX_ struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_USE_SPARE_CHECK;

    const iirex_literal_check * const fixed = &tree->search.checks[NU_CHECK_FIXED];
    const iirex_literal_check * const spare = &tree->search.checks[NU_CHECK_SPARE];
    iirex_literal_check * const floating = &tree->search.checks[NU_CHECK_FLOATING];
    if (!spare->chars || !iirex_check_fits(tree, spare))
        return;
    bool idle = !iirex_check_fits(tree, floating);
    if (fixed->id && iirex_check_fits(tree, fixed)) {
        if (iirex_check_implies(tree, fixed, spare)
            || spare->offset.min < fixed->offset.min)
            return;
        idle = idle || iirex_check_implies(tree, fixed, floating)
            /* See iirex_order_checks(). */
            || (floating->offset.min < fixed->offset.min
                && floating->chars <= fixed->chars);
    }
    if (idle)
        *floating = *spare;
}

/* Build the search plan. This is the one place that decides which
 * facts are safe to use.
 *
 * A backtracking verb can end the search or move where it resumes, so
 * text that follows a verb is not text that every attempt needs.
 * prefix_end limits the forward scan for checks. Stop at a verb,
 * a call that might reach one or die, the test of a property that is not
 * defined yet, or a pattern built at run time. If the scan reaches
 * tree->count, consider the full plan. Otherwise use the reduced plan. It
 * can still inspect the whole tree to find opening text shared by all arms
 * before any verb can run.
 *
 * Behind a pattern built at run time the literal text and the least length
 * still count, but only to end the search. See iirex_text_behind_block().
 *
 * Both plans must respect the order of the executor's two checks. */
static void
S_iirex_plan_search(pTHX_ RExC_state_t *pRExC_state, const iirex_width_entry *widths)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_SEARCH;

    struct iirex_tree *tree = pRExC_state->iirex;
    const bool has_gpos = cBOOL(RExC_seen & REG_GPOS_SEEN);
    const bool multiline = cBOOL(RExC_flags & RXf_PMf_MULTILINE);
    /* Node zero is a valid start class for a top-level trie. */
    tree->search.start_class = tree->count;
    tree->search.behind_block = tree->count;
    /* A pattern that a block returns can have a verb too. */
    const bool returned = cBOOL(RExC_rx->intflags & PREGf_DYNAMIC_EVAL);
    const bool has_verbs = (RExC_seen & REG_VERBARG_SEEN) || returned;
    ENTER;
    bool none = false;
    bool *effects = &none;
    /* A search for the text of a call could leave out an attempt that runs
     * a block today, even if the text comes before the block: the search
     * also wants room for the rest of the match behind the text. */
    const bool calls = (RExC_seen & REG_RECURSE_SEEN) && !tree->search.has_code;
    if (has_verbs || calls) {
        Newxz(effects, tree->count, bool);
        SAVEFREEPV(effects);
        S_iirex_reachable_effects(aTHX_ tree, effects);
    }
    tree->search.prefix_end = iirex_search_prefix(tree, has_verbs, effects, false);
    if (!has_gpos && !tree->search.prefix_end) {
        LEAVE;
        return;
    }

    /* Mortal SVs retained by the plan live through emission in the
     * caller's temporary scope. */
    iirex_position *positions;
    Newxz(positions, tree->count, iirex_position);
    SAVEFREEPV(positions);
    iirex_positions(tree, widths, NULL, positions);
    /* If a call ends the prefix because it can reach a verb, it can still
     * have text in front of the verb, unless it can also die. */
    const U32 prefix_end = tree->search.prefix_end;
    U32 text_end = returned
                 ? iirex_search_prefix(tree, cBOOL(RExC_seen & REG_VERBARG_SEEN),
                                       effects, true)
                 : prefix_end;
    tree->search.prefix_end = text_end;
    if (text_end < tree->count && tree->nodes[text_end]->kind == NU_CALL)
        tree->search.prefix_end++;
    S_iirex_plan_start_min(aTHX_ pRExC_state, positions);
    const U32 calls_end = tree->search.prefix_end;
    text_end = MIN(text_end, calls_end);
    tree->search.prefix_end = MIN(prefix_end, text_end);
    const bool cuts = RExC_cuts.seen_cut && RExC_text_before_gpos;
    const bool plain_gpos = has_gpos
                         && iirex_plan_gpos(tree, positions, cuts);
    /* An initial \G needs no backup from pos(), even when it occurs
     * in only one arm. A later one is planned around only when every
     * path passes it. With \G in some arm or under a lookaround the
     * starts the executor tries are not well defined, so the plan
     * leaves them alone. */
    if (!has_gpos
        || (tree->search.prefix_end
            && (plain_gpos || (!(tree->search.anchors & PREGf_GPOS_FLOAT)
                               && !tree->search.gofs))))
    {
        const bool full = tree->search.prefix_end == tree->count;
        if (text_end == tree->count)
            iirex_mark_tails(tree, positions, multiline);
        iirex_choose_literals(tree, positions, widths, 0,
                              iirex_literal_prefix(tree), tree->search.checks);
        if (tree->features.folds || tree->features.simple_folds)
            iirex_fold_checks(tree, positions, 0, tree->search.prefix_end,
                              tree->search.checks);
        if (text_end > tree->search.prefix_end)
            iirex_text_behind_block(tree, positions, widths,
                                    tree->search.prefix_end, text_end,
                                    tree->used && !(RExC_seen & REG_RECURSE_SEEN));
        tree->search.start_class = iirex_start_class(tree, positions, widths);
        if (full) {
            tree->search.anchors |= iirex_start_anchors(tree, positions,
                                                        tree->count);
            const bool word_plans = !(RExC_seen & NU_SEEN_VERB_OR_CODE)
                                 && tree->used && (tree->features.literals > 1
                                     || tree->features.quantifiers
                                     || tree->features.references);
            const bool call_edge_plan = calls && word_plans
                                     && IIREX_OPTIMIZE_EDGE_WORDS
                                     && !tree->features.late_sets
                                     && !IIREX_PENDING_FOLD(tree);
            if (!(RExC_seen & NU_SEEN_VERB_OR_CODE)) {
                iirex_shared_words(tree, positions, widths,
                                   !has_gpos);
                /* The literal pass already covers a lone word, however
                 * many other atoms surround it. A repeat, call or
                 * backreference can supply a second copy. */
                if (word_plans)
                    iirex_word_runs(tree, positions, widths, false);
            }
            else if (IIREX_OPTIMIZE_EDGE_WORDS && tree->used && !has_gpos
                     && !(RExC_seen & REG_PESSIMIZE_SEEN))
                iirex_edge_runs(tree, iirex_body_words(tree), positions, NULL, FALSE);
            iirex_plan_end(tree, positions, tree->search.checks, multiline);

            /* Every successful path must consume this class just before
             * the end. In a single top-level sequence the two leaves are
             * adjacent in preorder. Even a repeated class must consume
             * its last character there, provided it cannot be skipped.
             * Use the anchor's own flags, so (?-m:$) qualifies under /m. */
            if (tree->count >= 4 && tree->nodes[1]->after == tree->count
                && !(RExC_seen & (NU_SEEN_VERB_OR_CODE | REG_RECURSE_SEEN))
                && !pRExC_state->code_blocks)
            {
                const U32 id = tree->count - 2;
                const iirex_node *atom = tree->nodes[id];
                const iirex_node *end = tree->nodes[id + 1];
                if (end->parent == 1 && end->kind == NU_ANCHOR
                    && (end->op == EOS || end->op == SEOL) && end->repeat_min
                    && atom->parent == 1 && atom->repeat_min
                    && (atom->kind == NU_SET || atom->kind == NU_POSIX))
                    tree->search.end_class = id;
            }
            if (!has_gpos && !pRExC_state->code_blocks
                && !(RExC_seen & (NU_SEEN_VERB_OR_CODE | REG_RECURSE_SEEN)))
            {
                iirex_plan_tail(tree, positions);
                if (!tree->search.tail_flags)
                    iirex_plan_tail_row(tree);
            }

            if (IIREX_OPTIMIZE_GROUP_TAIL)
                iirex_promote_group_tail(tree, positions, widths);
            if (calls)
                iirex_called_text(tree, widths, effects, calls_end);
            if (call_edge_plan) {
                /* Compare with the text the ordinary plan will install. */
                iirex_use_spare_check(tree);
                iirex_edge_runs(tree, iirex_body_words(tree), positions,
                                widths, TRUE);
            }
            iirex_use_spare_check(tree);
            iirex_order_checks(tree->search.checks);
            /* Last, as it has to know all other texts */
            if (tree->used && tree->features.references
                && !(RExC_seen & NU_SEEN_VERB_OR_CODE))
                iirex_word_runs(tree, positions, widths, true);

            /* Even a verb in a skipped group makes the matcher update
             * $REGMARK and $REGERROR. */
            tree->search.check_all = !(RExC_seen & REG_VERBARG_SEEN)
                                  && iirex_literal_only(tree);
            iirex_plan_runs(tree, plain_gpos);
            iirex_plan_initials(pRExC_state, positions, widths);
            /* Keep the fixed word through initial-character planning.
             * The start anchor leaves only one position, so replacing
             * the word with a synthetic start class adds a second test
             * there on every successful tail check. */
            if (IIREX_OPTIMIZE_REPEAT_TAIL && tree->features.group_repeat
                && tree->features.quantifiers >= 2 && !has_gpos && !multiline
                && !(RExC_seen & (NU_SEEN_VERB_OR_CODE | REG_RECURSE_SEEN)))
                iirex_prefer_tail(tree);
        }
        else {
            /* The floating word is text every path needs before the
             * first verb can run, so a start without it reaches no
             * verb. A SKIP moves the next start forward, and the
             * executor does not back up from the next occurrence of
             * the word to a start before that. On "aaabc",
             * .?a(*SKIP)b retries at 2, never at 1.
             *
             * An anchor that every path passes before the first verb
             * fails an attempt before any verb can fire. Starts that
             * the anchor rules out are safe to skip. */
            tree->search.anchors |= iirex_start_anchors(tree, positions,
                                               tree->search.prefix_end);
            if (calls)
                iirex_called_text(tree, widths, effects, calls_end);
            iirex_use_spare_check(tree);
            iirex_order_checks(tree->search.checks);
            if (!has_gpos && !(RExC_seen & REG_PESSIMIZE_SEEN))
                iirex_plan_runs(tree, FALSE);
            if (IIREX_OPTIMIZE_EDGE_WORDS && tree->used && !has_gpos
                && !(RExC_seen & REG_PESSIMIZE_SEEN))
            {
                /* The opening text can be a longer fixed text. */
                iirex_edge_runs(tree, iirex_body_words(tree), positions, NULL, FALSE);
                iirex_use_spare_check(tree);
            }
            /* The first character is tested before any verb that
             * comes after it, on every path. */
            if (!has_gpos)
                iirex_plan_initials(pRExC_state, positions, widths);
        }
    }
    else if (has_gpos && tree->search.prefix_end == tree->count
             && !tree->search.has_code && !tree->features.calls
             && !tree->features.late_sets && !RExC_contains_locale
             && !(RExC_seen & NU_SEEN_VERB_OR_CODE))
    {
        /* The executor backs up to the earliest start before using these
         * checks. Leave anchors and the other search plans alone here. */
        iirex_choose_literals(tree, positions, widths, 0, tree->count,
                              tree->search.checks);
        if (tree->features.folds || tree->features.simple_folds)
            iirex_fold_checks(tree, positions, 0, tree->count,
                              tree->search.checks);
        iirex_use_spare_check(tree);
        iirex_order_checks(tree->search.checks);
        tree->search.start_class = iirex_start_class(tree, positions, widths);
        iirex_plan_initials(pRExC_state, positions, widths);
    }
    LEAVE;
}

/* Testing the next character at a call.
 *
 * In a grammar most calls fail on the first character that they look at. By
 * then the matcher has saved the captures and made a frame for the call. For
 * each group that is called, work out with which next characters a run of its
 * body has to be made. With any other the call can fail at once.
 *
 * A run has to be made if it can take text, if it can match without taking
 * any, or if there is something to see even though it fails: a code block that
 * runs, a verb, the lookup of a property that was not defined, a warning, or
 * the error about an infinite recursion. What a run does after it has taken a
 * character needs no looking at, except in a lookaround, which can take text
 * and then fail or take nothing for the body around it.
 *
 * Everything is worked out for one next character at a time, so that in
 * (?=a(?{ f() }))x the block matters for an 'a' only. A set has a bit for each
 * value of the first byte of a character, and one for the end of the subject.
 * Only the characters that are the same in a byte string and in UTF-8 are kept
 * apart. All others count as one, and a set has them if it can have one. */

/* What can come of running a part of the pattern, by the next character */
struct iirex_first {
    reg_byte_set take;      /* It can take text. */
    reg_byte_set pass;      /* It can match without taking text. */
    reg_byte_set acts;      /* There can be something to see. */
    reg_byte_set once;      /* It is certain to match without taking text, in one
                             * way only, and there is nothing to see. */
};

/* A node whose children are being gone through */
struct iirex_first_frame {
    U32 id;
    U32 next;               /* The child to look at now */
    bool body;              /* The body of a group for a call, without the
                             * repeat that the group has where it is written */
    iirex_first sum;        /* What the children up to here come to */
};

struct iirex_first_plan {
    reg_byte_set all;       /* Every character, and the end */
    reg_byte_set some;      /* Every character */
    reg_byte_set other;     /* Those that are not kept apart */
    bool *loud;             /* By node, see S_iirex_loud_nodes(). NULL if there
                             * is no lookaround. */
    U32 *slots;             /* By group: which result is its own, or zero */
    iirex_first *results;
    U8 *states;             /* By result */
    SV *stack;              /* The buffer of S_iirex_first_group() */
};

enum { IIREX_FIRST_NEW, IIREX_FIRST_OPEN, IIREX_FIRST_DONE };

PERL_STATIC_INLINE void
S_iirex_first_add(reg_byte_set *set, const reg_byte_set *more)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_ADD;

    for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
        set->bits[i] |= more->bits[i];
}

/* Add those of 'more' that are in 'limit' too. */
PERL_STATIC_INLINE void
S_iirex_first_add_within(reg_byte_set *set, const reg_byte_set *more,
                         const reg_byte_set *limit)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_ADD_WITHIN;

    for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
        set->bits[i] |= more->bits[i] & limit->bits[i];
}

PERL_STATIC_INLINE bool
S_iirex_first_is_empty(const reg_byte_set *set)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_IS_EMPTY;

    U32 any = 0;
    for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
        any |= set->bits[i];
    return !any;
}

/* Make 'set' the characters with which nothing at all can come of 'first'. */
PERL_STATIC_INLINE void
S_iirex_first_never(reg_byte_set *set, const iirex_first *first,
                    const iirex_first_plan *plan)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_NEVER;

    for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
        set->bits[i] = plan->all.bits[i]
                     & ~(first->take.bits[i] | first->pass.bits[i] | first->acts.bits[i]);
}

/* Whether running this node by itself can be seen from outside, other than by
 * whether it matches. If 'other' is not NULL, *other is set for a warning that
 * only a character that is not kept apart can lead to. All of /l counts, since
 * it can warn about the locale. */
static bool
S_iirex_is_loud(const struct iirex_tree *tree, const iirex_node *node, bool *other)
{
    PERL_ARGS_ASSERT_IIREX_IS_LOUD;

    switch (node->kind) {
        case NU_LITERAL:
            return node->op == EXACTL || node->op == EXACTFL || node->op == EXACTFLU8
                || (node->op == EXACTFS && node->fold_charset == REGEX_LOCALE_CHARSET);
        case NU_CODEPOINT:
            return node->op == ANYOFL;
        case NU_POSIX:
            return node->op == POSIXL || node->op == NPOSIXL;
        case NU_BOUNDARY:
            return node->op == BOUNDL || node->op == NBOUNDL;
        case NU_SET: {
            const resolved_regclass *set = &tree->classes[IIREX_SET_ID(node)];
            if (set->runtime_defns || set->locale || set->locale_only
                || set->locale_properties || set->posixl)
                return true;
            U8 flags = set->flags;
            if (flags & ANYOF_WARN_SUPER__shared) {
                /* Under /d the same bit is about the bytes above ASCII. */
                if (!set->depends) {
                    if (!other)
                        return true;
                    *other = true;
                }
                flags &= ~ANYOF_WARN_SUPER__shared;
            }
            return cBOOL(flags);
        }
        case NU_VERB:
            return IIREX_LABEL(node)
                || (IIREX_VERB(node) != NU_FAIL && IIREX_VERB(node) != NU_ACCEPT);
        case NU_BACKREF:
            return node->op == REFFL || node->op == REFFLN;
        case NU_SEQUENCE: case NU_CHOICE: case NU_CAPTURE: case NU_RESET:
        case NU_CONDITIONAL: case NU_CALL: case NU_ASSERTION: case NU_ATOMIC:
        case NU_ANCHOR: case NU_LINEBREAK: case NU_GRAPHEME: case NU_CLASS:
        case NU_SCRIPT_RUN:
            return false;
        default:
            return true;
    }
}

/* Mark the nodes that can lead to something loud, with or without text before
 * it, and by way of calls. Any recursion counts, as it could turn out not to
 * end. So start from the leaves and unmark a node once everything that it leads
 * to is unmarked. What is left leads to a loud node or back to itself. */
static bool *
S_iirex_loud_nodes(pTHX_ const struct iirex_tree *tree)
{
    PERL_ARGS_ASSERT_IIREX_LOUD_NODES;

    iirex_node * const *nodes = tree->nodes;
    const U32 count = tree->count;
    bool *loud;
    U32 *edges;             /* How many nodes that it leads to are marked */
    U32 *first_call;        /* The calls to each group, as linked lists */
    U32 *next_call;
    U32 *queue;
    U32 queued = 0;

    Newx(loud, count, bool);
    SAVEFREEPV(loud);
    ENTER;
    Newxz(edges, count, U32);
    SAVEFREEPV(edges);
    Newxz(first_call, count, U32);
    SAVEFREEPV(first_call);
    Newxz(next_call, count, U32);
    SAVEFREEPV(next_call);
    Newx(queue, count, U32);
    SAVEFREEPV(queue);

    for (U32 i = 0; i < count; i++) {
        loud[i] = true;
        if (i)
            edges[nodes[i]->parent]++;
        if (nodes[i]->kind == NU_CALL) {
            const U32 body = iirex_call_body(tree, nodes[i]);
            next_call[i] = first_call[body];
            first_call[body] = i;
            edges[i]++;
        }
        /* An edge that nothing takes away */
        else if (iirex_is_loud(tree, nodes[i], NULL))
            edges[i]++;
    }
    for (U32 i = 0; i < count; i++)
        if (!edges[i])
            queue[queued++] = i;
    while (queued) {
        const U32 i = queue[--queued];
        loud[i] = false;
        if (i && !--edges[nodes[i]->parent])
            queue[queued++] = nodes[i]->parent;
        for (U32 call = first_call[i]; call; call = next_call[call])
            if (!--edges[call])
                queue[queued++] = call;
    }
    LEAVE;
    return loud;
}

/* The next characters with which a literal, a class or the like can match. The
 * set may have too many, but must not lack one. Where a fold can go over an
 * edge, a character that is not kept apart can supply just the part of its fold
 * that is wanted here, so take all of those. */
static void
S_iirex_first_text(pTHX_ const struct iirex_tree *tree, const iirex_node *node,
                   const iirex_first_plan *plan, reg_byte_set *take)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_TEXT;

    bool other = IIREX_PENDING_FOLD(tree);
    switch (node->kind) {
        case NU_LITERAL: {
            const U8 *s = (const U8 *)tree->literals + IIREX_OFFSET(node);
            const U8 *end = s + IIREX_LITERAL(node).match_length;
            UV cp = tree->utf8 ? utf8_to_uv_or_die(s, end, NULL) : *s;
            if (node->op == EXACTFS || isEXACTFish(node->op)) {
                /* Whatever the rules are, the first character of the subject
                 * has a fold that begins like the full fold of this one, or it
                 * is not kept apart. */
                U8 folded[UTF8_MAXBYTES_CASE + 1];
                STRLEN len;
                cp = isASCII(cp) ? (UV)toLOWER_A(cp)
                                 : fold_for_compiling(cp, folded, &len, FOLD_FLAGS_FULL);
                other = true;
                if (UVCHR_IS_INVARIANT(cp))
                    REG_BYTE_SET_ADD(take, toUPPER_A(cp));
            }
            if (UVCHR_IS_INVARIANT(cp))
                REG_BYTE_SET_ADD(take, cp);
            else
                other = true;
            break;
        }
        case NU_POSIX: {
            const bool negated = inRANGE(node->op, NPOSIXD, NPOSIXA);
            for (unsigned c = 0; c < 256; c++) {
                if (UVCHR_IS_INVARIANT(c)
                    && cBOOL(generic_isCC_A_(c, IIREX_POSIX_ID(node))) != negated)
                    REG_BYTE_SET_ADD(take, c);
            }
            if (node->op != POSIXA)
                other = true;
            break;
        }
        case NU_SET: {
            const resolved_regclass *set = &tree->classes[IIREX_SET_ID(node)];
            /* A class with a sequence in it, or whose letters can match a part of
             * a fold, can match more than its characters. */
            if (!set->codepoints || set->multi_matches || set->excluded
                || set->complements || set->required || set->waiting
                || (other && set->folded_letters))
            {
                iirex_first_add(take, &plan->some);
                return;
            }
            const UV len = invlist_len_(set->codepoints);
            const UV *ranges = len ? invlist_array(set->codepoints) : NULL;
            bool in = set->invert;
            UV i = 0;
            for (unsigned c = 0; c < 256; c++) {
                while (i < len && ranges[i] <= c) {
                    in = !in;
                    i++;
                }
                if (in && UVCHR_IS_INVARIANT(c))
                    REG_BYTE_SET_ADD(take, c);
            }
            if (set->invert || set->utf8_only || set->flags
                || (len && (len & 1 || !UVCHR_IS_INVARIANT(ranges[len - 1] - 1))))
                other = true;
            break;
        }
        case NU_CLASS:
            iirex_first_add(take, &plan->some);
            if (node->op == REG_ANY)
                REG_BYTE_SET_REMOVE(take, '\n');
            return;
        case NU_LINEBREAK:
            for (unsigned c = 0; c < 256; c++)
                if (UVCHR_IS_INVARIANT(c) && generic_isCC_A_(c, CC_VERTSPACE_))
                    REG_BYTE_SET_ADD(take, c);
            other = true;
            break;
        default:
            iirex_first_add(take, &plan->some);
            return;
    }
    if (other)
        iirex_first_add(take, &plan->other);
}

/* What can come of one node whose children need no looking at */
static void
S_iirex_first_leaf(pTHX_ const struct iirex_tree *tree, U32 id,
                   const iirex_first_plan *plan, iirex_first *first)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_LEAF;

    const iirex_node *node = tree->nodes[id];
    bool other = false;
    Zero(first, 1, iirex_first);
    if (iirex_is_loud(tree, node, &other)) {
        first->acts = plan->all;
        return;
    }
    if (other)
        first->acts = plan->other;

    switch (node->kind) {
        case NU_LITERAL:
            if (!IIREX_LITERAL(node).match_length) {
                first->pass = first->once = plan->all;
                break;
            }
            /* FALLTHROUGH */
        case NU_CODEPOINT: case NU_POSIX: case NU_SET: case NU_CLASS:
        case NU_LINEBREAK: case NU_GRAPHEME:
            iirex_first_text(tree, node, plan, &first->take);
            break;
        case NU_ANCHOR:
            /* These three look at the next character and at nothing else, or
             * can only fail for more reasons. */
            if (node->op == EOS || node->op == SEOL || node->op == MEOL) {
                REG_BYTE_SET_ADD(&first->pass, REG_BYTE_SET_END);
                REG_BYTE_SET_ADD(&first->once, REG_BYTE_SET_END);
                if (node->op != EOS)
                    REG_BYTE_SET_ADD(&first->pass, '\n');
                if (node->op == MEOL)
                    REG_BYTE_SET_ADD(&first->once, '\n');
                break;
            }
            first->pass = plan->all;
            break;
        case NU_ASSERTION:
            /* A lookbehind goes by the text before this place. Any other
             * that comes here is empty. */
            if (plan->loud[id])
                first->acts = plan->all;
            if (IIREX_ASSERTION(node) == NU_NEGATIVE_LOOKAHEAD)
                break;
            /* FALLTHROUGH */
        case NU_BOUNDARY: case NU_CHOICE: case NU_RESET: case NU_SCRIPT_RUN:
            first->pass = plan->all;
            break;
        case NU_CONDITIONAL: /* A DEFINE */
        case NU_SEQUENCE: case NU_CAPTURE: case NU_ATOMIC:
            first->pass = first->once = plan->all;
            break;
        case NU_VERB:
            /* An ACCEPT ends the call, or a lookaround in it, so what comes
             * next is not what is written next. */
            if (IIREX_VERB(node) != NU_FAIL)
                first->acts = plan->all;
            break;
        default:
            /* A backreference can stand for any text. */
            first->acts = plan->all;
            break;
    }
}

/* The children have been gone through. Turn what they come to into what the
 * node does in one iteration. */
static void
S_iirex_first_close(const struct iirex_tree *tree, U32 id,
                    const iirex_first_plan *plan, iirex_first *sum)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_CLOSE;

    const iirex_node *node = tree->nodes[id];
    if (node->kind == NU_CONDITIONAL) {
        /* It can do without a second arm. */
        const U32 arm = iirex_conditional_first_arm(tree->nodes, id);
        if (arm >= node->after || tree->nodes[arm]->after >= node->after)
            sum->pass = plan->all;
        Zero(&sum->once, 1, reg_byte_set);
    }
    else if (node->kind == NU_SCRIPT_RUN)
        Zero(&sum->once, 1, reg_byte_set);
    else if (node->kind == NU_ASSERTION) {
        /* Once the body has taken text, anything in it can run. */
        if (plan->loud[id])
            iirex_first_add(&sum->acts, &sum->take);
        if (IIREX_ASSERTION(node) == NU_POSITIVE_LOOKAHEAD)
            iirex_first_add(&sum->pass, &sum->take);
        else {
            /* It fails where the body is certain to match. */
            const reg_byte_set matches = sum->once;
            iirex_first_never(&sum->once, sum, plan);
            for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
                sum->pass.bits[i] = plan->all.bits[i] & ~matches.bits[i];
        }
        Zero(&sum->take, 1, reg_byte_set);
    }
}

/* Add a child to what its parent comes to so far. */
static void
S_iirex_first_merge(const struct iirex_tree *tree, U32 parent, U32 child,
                    const iirex_first_plan *plan, iirex_first *sum,
                    const iirex_first *first)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_MERGE;

    const iirex_node *node = tree->nodes[parent];
    const iirex_node *part = tree->nodes[child];
    reg_byte_set pass = first->pass;
    reg_byte_set once = first->once;
    if (!part->repeat_min) {
        pass = plan->all;
        iirex_first_never(&once, first, plan);
    }
    else if (part->repeat_max > 1)
        Zero(&once, 1, reg_byte_set);

    if (node->kind == NU_SEQUENCE) {
        iirex_first_add_within(&sum->take, &first->take, &sum->pass);
        iirex_first_add_within(&sum->acts, &first->acts, &sum->pass);
        for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++) {
            sum->pass.bits[i] &= pass.bits[i];
            sum->once.bits[i] &= once.bits[i];
        }
        return;
    }
    /* There is one way only if just one of the alternatives can do anything. */
    reg_byte_set before, after;
    iirex_first_never(&before, sum, plan);
    iirex_first_never(&after, first, plan);
    for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++)
        sum->once.bits[i] = (sum->once.bits[i] & after.bits[i] & ~pass.bits[i])
                          | (once.bits[i] & before.bits[i]);

    iirex_first_add(&sum->acts, &first->acts);
    /* The test of a condition is not one of its arms. */
    if (node->kind == NU_CONDITIONAL
        && child < iirex_conditional_first_arm(tree->nodes, parent))
        return;
    iirex_first_add(&sum->take, &first->take);
    iirex_first_add(&sum->pass, &pass);
}

/* Work out one group, with all groups that it needs for that.
 *
 * A call is replaced with the result for its group, and so is a group that is
 * written here and called from elsewhere. If there is no result yet, get that
 * first. A group that is reached again while it is being worked out, at the
 * same place in the subject, is one whose call would die there. That makes
 * those next characters something to see for the group that has the call, and
 * so for each group that leads to it. Then no second round is needed.
 *
 * Each node is on the stack at most once. */
static void
S_iirex_first_group(pTHX_ const struct iirex_tree *tree,
                    const iirex_first_plan *plan, U32 group)
{
    PERL_ARGS_ASSERT_IIREX_FIRST_GROUP;

    iirex_node * const *nodes = tree->nodes;
    iirex_first_frame *frames = (iirex_first_frame *)SvPVX(plan->stack);
    Size_t used = 0;
    U32 enter = group ? tree->captures[group].node : 0;
    bool body = true;

    for (;;) {
        if ((used + 1) * sizeof(iirex_first_frame) > SvLEN(plan->stack))
            frames = (iirex_first_frame *)sv_grow(plan->stack,
                                          2 * used * sizeof(iirex_first_frame));
        iirex_first_frame *frame = &frames[used++];
        frame->id = enter;
        frame->next = enter + 1;
        frame->body = body;
        Zero(&frame->sum, 1, iirex_first);
        if (nodes[enter]->kind == NU_SEQUENCE || enter + 1 == nodes[enter]->after)
            frame->sum.pass = frame->sum.once = plan->all;
        if (body)
            plan->states[plan->slots[enter ? IIREX_CAPTURE_ID(nodes[enter]) : 0]]
                = IIREX_FIRST_OPEN;

        /* Go on until there is another node to enter. */
        for (;;) {
            frame = &frames[used - 1];
            const iirex_node *node = nodes[frame->id];
            const U32 child = frame->next;
            iirex_first first;
            if (child >= node->after
                || (node->kind == NU_SEQUENCE && iirex_first_is_empty(&frame->sum.pass)))
            {
                iirex_first_close(tree, frame->id, plan, &frame->sum);
                if (frame->body) {
                    const U32 slot = plan->slots[frame->id ? IIREX_CAPTURE_ID(node) : 0];
                    plan->results[slot] = frame->sum;
                    plan->states[slot] = IIREX_FIRST_DONE;
                    /* The frame below has yet to look at this one. */
                    if (!--used)
                        return;
                    continue;
                }
                const U32 id = frame->id;
                first = frame->sum;
                used--;
                frame--;
                iirex_first_merge(tree, frame->id, id, plan, &frame->sum, &first);
                frame->next = nodes[id]->after;
                continue;
            }

            const iirex_node *part = nodes[child];
            U32 slot = 0;
            if (part->repeat_min > part->repeat_max) {
                frame->next = part->after;
                if (node->kind == NU_SEQUENCE) {
                    Zero(&frame->sum.pass, 1, reg_byte_set);
                    Zero(&frame->sum.once, 1, reg_byte_set);
                }
                continue;
            }
            if (!part->repeat_max)
                Zero(&first, 1, iirex_first);
            else {
                if (part->kind == NU_CALL)
                    slot = plan->slots[IIREX_REF(part).target];
                else if (part->kind == NU_CAPTURE)
                    slot = plan->slots[IIREX_CAPTURE_ID(part)];
                if (slot && plan->states[slot] == IIREX_FIRST_DONE)
                    first = plan->results[slot];
                else if (slot && plan->states[slot] == IIREX_FIRST_OPEN) {
                    Zero(&first, 1, iirex_first);
                    first.acts = plan->all;
                }
                else if (slot) {
                    enter = part->kind == NU_CALL ? iirex_call_body(tree, part) : child;
                    body = true;
                    break;
                }
                else if (child + 1 == part->after || iirex_is_lookbehind(part)
                         || (part->kind == NU_CONDITIONAL
                             && IIREX_REF(part).predicate == NU_DEFINE))
                    iirex_first_leaf(tree, child, plan, &first);
                else {
                    enter = child;
                    body = false;
                    break;
                }
            }
            iirex_first_merge(tree, frame->id, child, plan, &frame->sum, &first);
            frame->next = part->after;
        }
    }
}

/* Make the tests for the calls. The matcher finds the test of a call by a
 * number in the GOSUB, which has one byte for it. So at most 255 groups get
 * one, and the calls to any others are made as before. */
static void
S_iirex_plan_call_tests(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_IIREX_PLAN_CALL_TESTS;

    struct iirex_tree *tree = pRExC_state->iirex;
    const U32 groups = RExC_npar;
    iirex_first_plan plan;
    U32 called = 0;

    /* The emitter reads these two. */
    Newxz(plan.slots, groups, U32);
    SAVEFREEPV(plan.slots);
    bool assertions = false;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (node->kind == NU_CALL && !plan.slots[IIREX_REF(node).target])
            plan.slots[IIREX_REF(node).target] = ++called;
        else if (node->kind == NU_ASSERTION)
            assertions = true;
    }
    if (!called)
        return;
    struct reg_call_tests *tests;
    Newxc(tests, REG_CALL_TESTS_SIZE(MIN(called, U8_MAX)), char, struct reg_call_tests);
    SAVEFREEPV(tests);
    tests->count = 0;

    ENTER;
    Zero(&plan.all, 1, reg_byte_set);
    Zero(&plan.other, 1, reg_byte_set);
    for (unsigned c = 0; c < REG_BYTE_SET_END; c++) {
        REG_BYTE_SET_ADD(&plan.all, c);
        if (!UVCHR_IS_INVARIANT(c))
            REG_BYTE_SET_ADD(&plan.other, c);
    }
    plan.some = plan.all;
    REG_BYTE_SET_ADD(&plan.all, REG_BYTE_SET_END);
    plan.loud = assertions ? iirex_loud_nodes(tree) : NULL;
    Newx(plan.results, called + 1, iirex_first);
    SAVEFREEPV(plan.results);
    Newxz(plan.states, called + 1, U8);
    SAVEFREEPV(plan.states);
    plan.stack = newSV(32 * sizeof(iirex_first_frame));
    SAVEFREESV(plan.stack);

    for (U32 group = 0; group < groups; group++) {
        const U32 slot = plan.slots[group];
        if (slot && plan.states[slot] == IIREX_FIRST_NEW)
            iirex_first_group(tree, &plan, group);
    }
    for (U32 group = 0; group < groups; group++) {
        const U32 slot = plan.slots[group];
        if (!slot)
            continue;
        plan.slots[group] = 0;
        iirex_first * const first = &plan.results[slot];
        reg_byte_set *run = &first->take;
        for (unsigned i = 0; i < REG_BYTE_SET_WORDS; i++) {
            run->bits[i] |= first->pass.bits[i] | first->acts.bits[i];
            assert(!(first->once.bits[i] & ~run->bits[i]));
            run->bits[i] &= ~first->once.bits[i];
        }
        if (tests->count == U8_MAX || memEQ(run, &plan.all, sizeof(*run)))
            continue;
        tests->test[tests->count].run = *run;
        tests->test[tests->count].skip = first->once;
        tests->test[tests->count].group = group;
        plan.slots[group] = ++tests->count;
    }
    LEAVE;
    if (tests->count) {
        tree->search.call_tests = tests;
        tree->search.call_slots = plan.slots;
    }
}

/* Keep a boundary start unless the whole pattern can do nothing there. */
static void
S_iirex_plan_boundary_first(pTHX_ RExC_state_t *pRExC_state)
{
    struct iirex_tree *tree = pRExC_state->iirex;
    const iirex_search_plan *search = &tree->search;
    if (search->start_class >= tree->count || !tree->width.min
        || search->dies_at_start || RExC_contains_locale
        || (RExC_seen & (REG_GPOS_SEEN | NU_SEEN_VERB_OR_CODE))
        || (RExC_rx->intflags & PREGf_DYNAMIC_EVAL)
        || (search->anchors & (PREGf_ANCH | PREGf_IMPLICIT | PREGf_SKIP))
        || search->checks[NU_CHECK_FIXED].id
        || search->checks[NU_CHECK_FLOATING].id)
        return;
    const iirex_node *bound = tree->nodes[search->start_class];
    if (bound->kind != NU_BOUNDARY || IIREX_BOUNDARY(bound) != TRADITIONAL_BOUND
        || (bound->op != BOUND && bound->op != BOUNDU && bound->op != BOUNDA))
        return;
    for (U32 i = 0; i < tree->count; i++) {
        const iirex_node *node = tree->nodes[i];
        if (i < search->start_class && node->kind != NU_SEQUENCE
            && node->kind != NU_CHOICE && node->kind != NU_CAPTURE
            && node->kind != NU_ATOMIC)
            return;
        if (node->kind == NU_CALL || node->kind == NU_BACKREF
            || node->kind == NU_EVAL || node->kind == NU_VERB
            || node->kind == NU_ASSERTION || node->kind == NU_CONDITIONAL
            || iirex_is_loud(tree, node, NULL))
            return;
    }

    ENTER;
    iirex_first_plan plan;
    Zero(&plan, 1, iirex_first_plan);
    for (unsigned c = 0; c < REG_BYTE_SET_END; c++) {
        REG_BYTE_SET_ADD(&plan.all, c);
        if (!UVCHR_IS_INVARIANT(c))
            REG_BYTE_SET_ADD(&plan.other, c);
    }
    plan.some = plan.all;
    REG_BYTE_SET_ADD(&plan.all, REG_BYTE_SET_END);
    Newxz(plan.slots, RExC_npar, U32);
    SAVEFREEPV(plan.slots);
    Newxz(plan.results, 1, iirex_first);
    SAVEFREEPV(plan.results);
    Newxz(plan.states, 1, U8);
    SAVEFREEPV(plan.states);
    plan.stack = newSV(32 * sizeof(iirex_first_frame));
    SAVEFREESV(plan.stack);
    S_iirex_first_group(aTHX_ tree, &plan, 0);
    iirex_first *first = &plan.results[0];
    reg_byte_set run = first->take;
    S_iirex_first_add(&run, &first->pass);
    S_iirex_first_add(&run, &first->acts);
    S_iirex_first_add(&run, &plan.other);
    for (unsigned c = 128; c < REG_BYTE_SET_END; c++)
        REG_BYTE_SET_ADD(&run, c);
    /* A set covering all letters passes too many word starts to be useful. */
    bool all_letters = true;
    const char *letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    for (; *letters; letters++) {
        if (!REG_BYTE_SET_HAS(&run, UCHARAT(letters))) {
            all_letters = false;
            break;
        }
    }
    if (!all_letters && !memEQ(&run, &plan.all, sizeof(run))) {
        Newx(tree->search.boundary_first, 1, reg_byte_set);
        *tree->search.boundary_first = run;
    }
    LEAVE;
    if (tree->search.boundary_first)
        SAVEFREEPV(tree->search.boundary_first);
}

#undef IIREX_CHECK_SLOT
