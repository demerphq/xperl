/* Letters that one character can match together.
 *
 * Under /i a sharp s matches ss, because its case fold is those two
 * letters. The matcher finds that only where the letters are next to
 * each other in one literal. s{2}, s?s and (?:a|s)s match two letters
 * one after the other as well, but have them in different nodes. Each is
 * the same as a pattern that has them side by side, by a law that has
 * nothing to do with case:
 *
 *     s{2}         ss
 *     s?s          (?:ss|s)
 *     (?:a|s)s     (?:as|ss)
 *     (?:ts)+      t(?:st)*s
 *     (?:s|t)+     a loop over a class of s and t
 *
 * This pass applies those laws, and only where they bring together two
 * letters that some fold has next to each other. A loop needs one more
 * step, since no literal is long enough for it. The class of such a loop
 * gains the characters whose whole fold is letters of the class, so that
 * s+ becomes [s\xDF]+ with the other characters like it. A loop over a
 * letter that has another behind it, as in s+t, becomes a loop over
 * characters with the last one apart. See S_nurex_fold_loop_then().
 *
 * A class that is written in the pattern matches one whole character of
 * the subject. It shares none with what is beside it or with another
 * iteration, so [st]s and [st]+ do not match a sharp s, and [st]+ is not
 * the same as (?:s|t)+. The pass has to run while the two can still be
 * told apart, before S_nurex_class_choices() makes a class of
 * alternatives. The parser turns a class whose members all have the same
 * fold, such as [sS], into a literal, and that is the letter. [\xDF] is a
 * group around the literal ss, marked as a class. It is text only where it
 * is beside other text, which it has always been joined to.
 *
 * nurex_fold_class_joins() makes that decision. A class for which it is
 * true takes part in the rules as an alternation of its letters does:
 * [st]s becomes (?:ss|[t]s), and a loop over it gains characters.
 *
 * A capture, an assertion, a call or a backreference sees the position
 * between two letters, and one character has none inside it. No letter
 * is moved past one of those, nor into or out of an atomic group. The
 * rules apply inside each of them on its own. An atomic group, a possessive
 * repeat and a lookaround keep the first match they find, and s*+ can then
 * take a sharp s that the ss after it needs. That is the right result,
 * since /^s*+ss$/ does not match ss either. Only letters move or are
 * copied, never a group that captures.
 *
 * The pass reads a sequence of the tree into a list of terms, rewrites
 * that, and writes the sequence back if a rule was used. Everything that
 * is derived from the tree, such as the minimum length and the start
 * class, is worked out afterwards and needs to know nothing about it.
 *
 * Under /d a sharp s matches ss only if the subject is UTF-8. Literals
 * see to that themselves, and a class keeps the sharp s that it gains in
 * the part that is for UTF-8 subjects. Nothing is done under /l, where
 * the folds are not known yet, nor under /aa, where no ASCII letter
 * matches a character that is not ASCII. */

/* Compile with -DNUREX_FOLD_ACROSS=0 to match a fold of several letters
 * only where the pattern has them in one literal. */
#ifndef NUREX_FOLD_ACROSS
#  define NUREX_FOLD_ACROSS 1
#endif

/* The largest count for which a repeated letter or word is written out.
 * s{2,3} becomes (?:sss|ss), so the text grows with the square of the
 * count. A repeat with a larger one stays as it is, and s{9} does not
 * match a sharp s. */
#define NUREX_FOLD_WRITE_OUT 8

/* The most alternatives that a repeat of a class with words is written as. */
#define NUREX_FOLD_WRITE_OUT_ARMS 128

/* Letters and class ranges are copied into adjacent alternatives.
 * A pattern that would need more than this many is left as it was. */
#define NUREX_FOLD_ROOM 0x100000

/* The letters that can be at one end of what a term matches, a bit for
 * each entry of Multi_char_fold_letters[], and whether the term can match
 * nothing. A term that sees a position has no letters and is not empty,
 * so nothing is joined to it or across it. */
struct nurex_fold_edge {
    U32 letters[MULTI_CHAR_FOLD_WORDS];
    bool empty;
};

/* What a pass over the tree finds in a node. */
struct nurex_fold_ends {
    nurex_fold_edge first, last;
    bool literal;               /* Nothing but text in one piece */
};

enum nurex_fold_kind {
    NU_FOLD_RUN,                /* Letters next to each other */
    NU_FOLD_CLASS,              /* A class, written or made by a rule */
    NU_FOLD_CHOICE,             /* Alternatives, each a NU_FOLD_ARM */
    NU_FOLD_ARM,
    NU_FOLD_REPEAT,             /* The terms below it, a number of times */
    NU_FOLD_CUT,                /* The same as one atomic group */
    NU_FOLD_NODE                /* Any other node, as it is */
};

struct nurex_fold_list {
    nurex_fold_term *first, *last;
};

/* Terms are not shared, so a rule may take one apart. */
struct nurex_fold_term {
    nurex_fold_term *next;
    nurex_fold_list body;
    nurex_node *node;           /* Where it comes from, or NULL */
    UV *text;                   /* A run: folded, one element a character */
    const resolved_regclass *set;
    /* A class: the letters that it stands for as alternatives. There are
     * none if nurex_fold_class_joins() is false for it. */
    U32 letters[MULTI_CHAR_FOLD_WORDS];
    U32 length;
    U32 min, max;
    enum nurex_fold_kind kind;
    bool lazy;
    bool new_set;               /* The set is not that of the node */
    bool whole;                 /* A node that keeps its quantifier */
    bool written_class;         /* A run that is all of a class, as in [\xDF] */
    bool bridge_considered;
};

/* One way to match a letter in the body of a loop. */
struct nurex_fold_atom {
    nurex_fold_atom *next;
    nurex_fold_term *set;       /* A class, or NULL for a letter */
    UV letter;
    bool whole;                 /* It can be all of an iteration */
};

struct nurex_fold_body {
    nurex_fold_atom *atoms;
    bool empty;                 /* Can match nothing, and tries that last */
    bool several;               /* Can match more than one letter */
};

struct nurex_fold {
    struct nurex_tree *tree;
    char *room;                 /* Memory for terms and text */
    STRLEN room_left;
    U32 letters_left;           /* See NUREX_FOLD_ROOM */
    bool depends;               /* The letters under /d, or those under /u */
    bool other;                 /* There are letters of the other sort */
    bool found;                 /* Two letters that a rule can join */
    bool changed;               /* A rule was used in this sequence */
    bool rewritten;             /* ... or in any */
    bool full;                  /* Out of room */
    bool ask;                   /* Leave the nodes where they are */
    bool has_then;              /* Synthetic alternatives would catch a cut */
};

#define NUREX_FOLD_HAS(set, i)  ((set)[(i) >> 5] & ((U32)1 << ((i) & 31)))
#define NUREX_FOLD_ADD(set, i)  ((set)[(i) >> 5] |= ((U32)1 << ((i) & 31)))
#define NUREX_FOLD_NO_LETTER    MULTI_CHAR_FOLD_LETTERS

/* The number of a letter in the table, or NUREX_FOLD_NO_LETTER if no
 * fold of several has it. */
static U32
S_nurex_fold_letter(UV cp)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LETTER;

    U32 low = 0, high = MULTI_CHAR_FOLD_LETTERS;
    while (low < high) {
        const U32 mid = (low + high) / 2;
        if (Multi_char_fold_letters[mid] < cp)
            low = mid + 1;
        else
            high = mid;
    }
    return low < MULTI_CHAR_FOLD_LETTERS && Multi_char_fold_letters[low] == cp
           ? low : NUREX_FOLD_NO_LETTER;
}

/* The same for a character of a run. The text of a /d literal has a
 * sharp s as itself, and with a UTF-8 subject that has an s at both ends. */
static U32
S_nurex_fold_end_letter(UV cp)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_END_LETTER;

    return nurex_fold_letter(cp == LATIN_SMALL_LETTER_SHARP_S ? 's' : cp);
}

/* Whether some fold has the second character after the first. */
static bool
S_nurex_fold_pair(UV first, UV second)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_PAIR;

    const U32 a = nurex_fold_end_letter(first);
    const U32 b = a == NUREX_FOLD_NO_LETTER ? a : nurex_fold_end_letter(second);
    return b != NUREX_FOLD_NO_LETTER && NUREX_FOLD_HAS(Multi_char_fold_next[a], b);
}

/* Whether one character can match the last letter of one thing and the
 * first of the next. */
static bool
S_nurex_fold_meet(const nurex_fold_edge *last, const nurex_fold_edge *first)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_MEET;

    for (U32 word = 0; word < MULTI_CHAR_FOLD_WORDS; word++) {
        if (!last->letters[word])
            continue;
        for (U32 i = 32 * word; i < MIN(32 * word + 32, MULTI_CHAR_FOLD_LETTERS); i++) {
            if (!NUREX_FOLD_HAS(last->letters, i))
                continue;
            for (U32 j = 0; j < MULTI_CHAR_FOLD_WORDS; j++)
                if (Multi_char_fold_next[i][j] & first->letters[j])
                    return true;
        }
    }
    return false;
}

/* Put one thing in front of what an edge describes, seen from that end.
 * What is behind it counts only if it can match nothing. */
static nurex_fold_edge
S_nurex_fold_before(nurex_fold_edge edge, const nurex_fold_edge *behind)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BEFORE;

    if (edge.empty) {
        for (U32 i = 0; i < MULTI_CHAR_FOLD_WORDS; i++)
            edge.letters[i] |= behind->letters[i];
        edge.empty = behind->empty;
    }
    return edge;
}

/* Either of two things. */
static nurex_fold_edge
S_nurex_fold_either(nurex_fold_edge edge, const nurex_fold_edge *other)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_EITHER;

    for (U32 i = 0; i < MULTI_CHAR_FOLD_WORDS; i++)
        edge.letters[i] |= other->letters[i];
    edge.empty |= other->empty;
    return edge;
}

/* Whether a literal has text that the pass can work with, and in the
 * sort of rules it is working with. */
static bool
S_nurex_fold_text(nurex_fold *fold, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_TEXT;

    if (node->kind != NU_LITERAL || !NUREX_LITERAL(node).match_length
        || (node->op != EXACTFU && node->op != EXACTFUP && node->op != EXACTF))
        return false;
    if ((node->op == EXACTF) == fold->depends)
        return true;
    fold->other = true;
    return false;
}

/* The members of a class, if it is a fixed set that can be put into
 * another one, and for the sort of rules that the pass is working with. */
static const resolved_regclass *
S_nurex_fold_class(nurex_fold *fold, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CLASS;

    if (node->kind != NU_SET || node->literal_form != NU_LITERAL_CLASS)
        return NULL;
    const struct nurex_tree *tree = fold->tree;
    const resolved_regclass *set = &tree->classes[NUREX_SET_ID(node)];
    if (node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET
        || !set->codepoints || (set->invert && !set->folded_letters) || set->locale
        || set->posixl || set->locale_only || set->runtime_defns)
        return NULL;
    const bool depends = !tree->utf8 && !tree->promote_unicode
        && get_regex_charset(NUREX_TEXT(node).class_flags) == REGEX_DEPENDS_CHARSET;
    if (depends == fold->depends)
        return set;
    if (nurex_fold_class_joins(node))
        fold->other = true;
    return NULL;
}

/* Mark the letters of folds that are in a class: those for which it has
 * the letter or a character that folds to it. The letters are the
 * characters written in it, one by one or as a range. A scoped class also
 * has the letters allowed by its resolved character set. */
static void
S_nurex_fold_class_letters(pTHX_ const nurex_node *node,
                           const resolved_regclass *set, U32 *letters)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CLASS_LETTERS;

    SV * const written = set->folded_letters ? set->folded_letters : set->letters;
    if (!written || !nurex_fold_class_joins(node))
        return;
    /* A letter above Latin-1 is not the fold of a Latin-1 character,
     * but for the micro sign, whose fold is in no longer one. */
    const bool high = invlist_highest(written) > U8_MAX;
    for (U32 i = 0; i < MULTI_CHAR_FOLD_LETTERS; i++) {
        const UV cp = Multi_char_fold_letters[i];
        if (cp > U8_MAX && !high)
            break;
        bool found = invlist_contains_cp_(written, cp);
        if (!found && !set->folded_letters) {
            U32 from;
            const U32 *rest;
            const Size_t count = inverse_folds_(cp, &from, &rest);
            for (Size_t j = 0; j < count && !found; j++)
                found = invlist_contains_cp_(written, j ? rest[j - 1] : from);
        }
        if (found)
            NUREX_FOLD_ADD(letters, i);
    }
}

static U32
S_nurex_next_written_fold(SV *written, bool byte_pattern, U32 at)
{
    PERL_ARGS_ASSERT_NUREX_NEXT_WRITTEN_FOLD;

    for (; at < C_ARRAY_LENGTH(Multi_char_folds); at++) {
        const UV cp = Multi_char_folds[at][0];
        if ((!byte_pattern || cp <= U8_MAX) && invlist_contains_cp_(written, cp))
            break;
    }
    return at;
}

/* Look for two letters that a rule could bring together. Only a pattern
 * that has some is read into terms. Letters in one literal, or in
 * literals next to each other, are together already. */
static nurex_fold_ends
S_nurex_fold_scan(pTHX_ nurex_fold *fold, const nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_SCAN;

    const struct nurex_tree *tree = fold->tree;
    nurex_fold_ends ends;
    Zero(&ends, 1, nurex_fold_ends);
    const resolved_regclass *set = NULL;

    if (node->kind == NU_SEQUENCE) {
        ends.first.empty = ends.last.empty = ends.literal = true;
        for (const nurex_node *child = node->first_child; child && !fold->found;
             child = child->next)
        {
            const nurex_fold_ends next = nurex_fold_scan(fold, child);
            if (!(ends.literal && next.literal)
                && nurex_fold_meet(&ends.last, &next.first))
                fold->found = true;
            ends.first = nurex_fold_before(ends.first, &next.first);
            ends.last = nurex_fold_before(next.last, &ends.last);
            ends.literal = next.literal;
        }
        /* One that begins with something else is not in one piece. */
        if (node->first_child && node->first_child != node->last_child)
            ends.literal = false;
        return ends;
    }

    if (node->kind == NU_CHOICE && node->first_child != node->last_child
        && !nurex_fold_class_joins(node))
        NOOP;
    else if (node->kind == NU_CHOICE || (node->kind == NU_RESET
                                         && node->first_child != node->last_child))
    {
        for (const nurex_node *arm = node->first_child; arm && !fold->found;
             arm = arm->next)
        {
            const nurex_fold_ends next = nurex_fold_scan(fold, arm);
            ends.first = nurex_fold_either(ends.first, &next.first);
            ends.last = nurex_fold_either(ends.last, &next.last);
            ends.literal = next.literal && arm == node->first_child && !arm->next;
        }
    }
    else if (nurex_fold_text(fold, node)) {
        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const U8 *end = p + NUREX_LITERAL(node).match_length;
        const U8 *q = tree->utf8 ? utf8_hop_back(end, -1, p) : end - 1;
        const U32 first = nurex_fold_end_letter(tree->utf8 ? valid_utf8_to_uv(p, NULL) : *p);
        const U32 last = nurex_fold_end_letter(tree->utf8 ? valid_utf8_to_uv(q, NULL) : *q);
        if (first != NUREX_FOLD_NO_LETTER)
            NUREX_FOLD_ADD(ends.first.letters, first);
        if (last != NUREX_FOLD_NO_LETTER)
            NUREX_FOLD_ADD(ends.last.letters, last);
        ends.literal = true;
    }
    else if ((set = nurex_fold_class(fold, node))) {
        nurex_fold_class_letters(node, set, ends.first.letters);
        ends.last = ends.first;
        if (node->fold_classes && set->folded_letters && set->letters
            && S_nurex_next_written_fold(set->letters, !tree->utf8, 0)
               < C_ARRAY_LENGTH(Multi_char_folds))
            fold->found = true;
    }
    else {
        for (const nurex_node *child = node->first_child; child && !fold->found;
             child = child->next)
            PERL_UNUSED_RESULT(nurex_fold_scan(fold, child));
    }

    if (node->quantified) {
        ends.literal = false;
        /* No rule is for a class with a maximum, unless it is written out. */
        const bool counted = set && node->repeat_max != REG_INFTY
            && !(tree->features.fold_class_counts && set->folded_letters
                 && node->repeat_max <= NUREX_FOLD_WRITE_OUT);
        if (!node->repeat_max || node->repeat_min > node->repeat_max
            || node->quantifier_mode == NU_POSSESSIVE)
        {
            /* Its letters can still meet each other. */
            if (node->repeat_max > 1 && node->repeat_min <= node->repeat_max
                && !counted && nurex_fold_meet(&ends.last, &ends.first))
                fold->found = true;
            Zero(&ends, 1, nurex_fold_ends);
            return ends;
        }
        if (node->repeat_max > 1 && !counted
            && nurex_fold_meet(&ends.last, &ends.first))
            fold->found = true;
        if (!node->repeat_min)
            ends.first.empty = ends.last.empty = true;
    }
    return ends;
}

/* Memory that lasts until the pattern is compiled. */
static void *
S_nurex_fold_alloc(pTHX_ nurex_fold *fold, STRLEN size)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ALLOC;

    size = (size + MEM_ALIGNBYTES - 1) / MEM_ALIGNBYTES * MEM_ALIGNBYTES;
    if (size > fold->room_left) {
        const STRLEN chunk = MAX(size, 4000);
        Newx(fold->room, chunk, char);
        SAVEFREEPV(fold->room);
        fold->room_left = chunk;
    }
    void * const block = fold->room;
    fold->room += size;
    fold->room_left -= size;
    return block;
}

static nurex_fold_term *
S_nurex_fold_term(pTHX_ nurex_fold *fold, U8 kind, nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_TERM;

    nurex_fold_term *term =
        (nurex_fold_term *)nurex_fold_alloc(fold, sizeof(nurex_fold_term));
    Zero(term, 1, nurex_fold_term);
    term->kind = (enum nurex_fold_kind)kind;
    term->node = node;
    return term;
}

static void
S_nurex_fold_append(nurex_fold_list *list, nurex_fold_term *term)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_APPEND;

    term->next = NULL;
    if (list->last)
        list->last->next = term;
    else
        list->first = term;
    list->last = term;
}

/* Move all terms of one list to the end of another. */
static void
S_nurex_fold_append_all(nurex_fold_list *list, const nurex_fold_list *more)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_APPEND_ALL;

    if (!more->first)
        return;
    if (list->last)
        list->last->next = more->first;
    else
        list->first = more->first;
    list->last = more->last;
}

/* Append 'count' copies of these letters as one run. */
static void
S_nurex_fold_append_text(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                         const UV *text, U32 length, U32 count)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_APPEND_TEXT;

    if (!length || !count)
        return;
    /* The count is at most NUREX_FOLD_WRITE_OUT. */
    if (length > fold->letters_left / count) {
        fold->full = true;
        return;
    }
    fold->letters_left -= length * count;
    nurex_fold_term *run = nurex_fold_term(fold, NU_FOLD_RUN, NULL);
    run->length = length * count;
    run->text = (UV *)nurex_fold_alloc(fold, run->length * sizeof(UV));
    for (U32 i = 0; i < count; i++)
        Copy(text, run->text + i * length, length, UV);
    nurex_fold_append(list, run);
}

/* The term that a list consists of, or NULL if it has none or several. */
static nurex_fold_term *
S_nurex_fold_only(const nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ONLY;

    return list->first == list->last ? list->first : NULL;
}

/* The end of a term. For a list, call nurex_fold_list_edge(). */
static nurex_fold_edge
S_nurex_fold_edge_of(const nurex_fold_term *term, bool last)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_EDGE_OF;

    nurex_fold_edge edge;
    Zero(&edge, 1, nurex_fold_edge);
    switch (term->kind) {
        case NU_FOLD_RUN: {
            const U32 letter = nurex_fold_end_letter(
                                   term->text[last ? term->length - 1 : 0]);
            if (letter != NUREX_FOLD_NO_LETTER)
                NUREX_FOLD_ADD(edge.letters, letter);
            break;
        }
        case NU_FOLD_CLASS:
            Copy(term->letters, edge.letters, MULTI_CHAR_FOLD_WORDS, U32);
            break;
        case NU_FOLD_CHOICE:
            for (const nurex_fold_term *arm = term->body.first; arm; arm = arm->next) {
                const nurex_fold_edge next = nurex_fold_edge_of(arm, last);
                edge = nurex_fold_either(edge, &next);
            }
            break;
        case NU_FOLD_ARM:
            return nurex_fold_list_edge(term->body.first, last);
        case NU_FOLD_REPEAT:
            if (term->max) {
                edge = nurex_fold_list_edge(term->body.first, last);
                edge.empty |= !term->min;
            }
            break;
        case NU_FOLD_CUT:
        case NU_FOLD_NODE:
            break;
    }
    return edge;
}

/* The end of a sequence that starts with this term. */
static nurex_fold_edge
S_nurex_fold_list_edge(const nurex_fold_term *term, bool last)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LIST_EDGE;

    nurex_fold_edge edge;
    Zero(&edge, 1, nurex_fold_edge);
    edge.empty = true;
    for (; term && (last || edge.empty); term = term->next) {
        const nurex_fold_edge next = nurex_fold_edge_of(term, last);
        edge = last ? nurex_fold_before(next, &edge)
                    : nurex_fold_before(edge, &next);
    }
    return edge;
}

/* A character written in a range can contribute an entire word. Put the
 * longer words ahead of the single-letter members, as for explicit folds
 * in a bracketed class. Several source characters can contribute the
 * same word. */
static void
S_nurex_fold_read_words(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                       nurex_fold_term *term)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_READ_WORDS;

    SV * const written = term->set->letters;
    const bool byte_pattern = !fold->tree->utf8;
    const U32 first = S_nurex_next_written_fold(written, byte_pattern, 0);
    if (first == C_ARRAY_LENGTH(Multi_char_folds)) {
        nurex_fold_append(list, term);
        return;
    }

    nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
    bool emitted[C_ARRAY_LENGTH(Multi_char_folds)] = { false };
    for (U32 length = 3; length >= 2; length--) {
        for (U32 i = first; i < C_ARRAY_LENGTH(Multi_char_folds);
             i = S_nurex_next_written_fold(written, byte_pattern, i + 1))
        {
            const U32 *row = Multi_char_folds[i];
            if ((row[3] == NUREX_FOLD_NO_LETTER ? 2U : 3U) != length)
                continue;
            bool duplicate = false;
            for (U32 j = first; j < i && !duplicate; j++)
                duplicate = emitted[j]
                    && memEQ(row + 1, Multi_char_folds[j] + 1, 3 * sizeof(*row));
            if (duplicate)
                continue;

            UV letters[3];
            for (U32 j = 0; j < length; j++)
                letters[j] = Multi_char_fold_letters[row[j + 1]];
            nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            if (fold->depends) {
                /* EXACTF keeps this character in byte subjects and reads
                 * its full fold in UTF-8 ones. */
                const UV cp = row[0];
                nurex_fold_append_text(fold, &arm->body, &cp, 1, 1);
            }
            else
                nurex_fold_append_text(fold, &arm->body, letters, length, 1);
            nurex_fold_append(&choice->body, arm);
            emitted[i] = true;
        }
    }
    if (term->set->has_single_chars) {
        nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
        nurex_fold_append(&arm->body, term);
        nurex_fold_append(&choice->body, arm);
    }
    nurex_fold_append(list, choice);
    fold->changed = true;
}

/* Read a node, leaving its quantifier aside. */
static void
S_nurex_fold_read_atom(pTHX_ nurex_fold *fold, nurex_node *node,
                       nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_READ_ATOM;

    const struct nurex_tree *tree = fold->tree;
    if (nurex_fold_text(fold, node)) {
        const U8 *p = (const U8 *)tree->literals + NUREX_OFFSET(node);
        const U32 bytes = NUREX_LITERAL(node).match_length;
        const U8 *end = p + bytes;
        nurex_fold_term *run = nurex_fold_term(fold, NU_FOLD_RUN, node);
        /* A pattern that was promoted from /d can still have a sharp
         * s that is not folded, for which there are two letters. */
        run->text = (UV *)nurex_fold_alloc(fold, 2 * bytes * sizeof(UV));
        while (p < end) {
            STRLEN len = 1;
            UV cp = tree->utf8 ? valid_utf8_to_uv(p, &len) : *p;
            p += len;
            if (!tree->utf8 && !fold->depends) {
                if (cp == LATIN_SMALL_LETTER_SHARP_S) {
                    run->text[run->length++] = 's';
                    cp = 's';
                }
                else if (cp != MICRO_SIGN)
                    cp = toLOWER_LATIN1(cp);
            }
            run->text[run->length++] = cp;
        }
        run->written_class = !nurex_fold_class_joins(node);
        nurex_fold_append(list, run);
        return;
    }

    const resolved_regclass *set = nurex_fold_class(fold, node);
    if (set) {
        nurex_fold_term *term = nurex_fold_term(fold, NU_FOLD_CLASS, node);
        /* The table of classes can move when one is added. */
        resolved_regclass *copy =
            (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*copy));
        *copy = *set;
        term->set = copy;
        nurex_fold_class_letters(node, set, term->letters);
        if (node->fold_classes && set->folded_letters && set->letters)
            S_nurex_fold_read_words(aTHX_ fold, list, term);
        else
            nurex_fold_append(list, term);
        return;
    }

    if (!nurex_fold_class_joins(node)) {
        if (node->kind == NU_CHOICE && node->first_child == node->last_child) {
            /* [\xDF] is a group around the ss. */
            nurex_fold_list text = { NULL, NULL };
            nurex_fold_read(fold, node->first_child, &text);
            nurex_fold_join(fold, &text);
            nurex_fold_term *run = nurex_fold_only(&text);
            if (run && run->kind == NU_FOLD_RUN) {
                run->node = node;
                run->written_class = true;
                nurex_fold_append(list, run);
                return;
            }
        }
        nurex_fold_append(list, nurex_fold_term(fold, NU_FOLD_NODE, node));
        return;
    }
    if (node->kind == NU_CHOICE && node->first_child
        && node->first_child == node->last_child
        && node->first_child->kind == NU_SEQUENCE)
    {
        nurex_fold_read(fold, node->first_child, list);
        return;
    }
    if ((node->kind == NU_CHOICE || node->kind == NU_RESET)
        && node->first_child != node->last_child)
    {
        nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, node);
        for (nurex_node *child = node->first_child; child; child = child->next) {
            nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, child);
            nurex_fold_read(fold, child, &arm->body);
            nurex_fold_append(&choice->body, arm);
        }
        nurex_fold_append(list, choice);
        return;
    }

    /* Nothing is moved over the edges of this one. */
    const bool changed = fold->changed;
    nurex_fold_inside(fold, node);
    fold->changed = changed;
    nurex_fold_append(list, nurex_fold_term(fold, NU_FOLD_NODE, node));
}

/* Turn a literal of characters that no fold has into letters, which can be
 * copied. A node can't. */
static void
S_nurex_fold_read_plain(pTHX_ nurex_fold *fold, nurex_fold_term *term)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_READ_PLAIN;

    const nurex_node *node = term->node;
    if (term->kind != NU_FOLD_NODE || term->whole || node->kind != NU_LITERAL
        || node->op != EXACT_NF || !NUREX_LITERAL(node).match_length)
        return;

    const bool utf8 = fold->tree->utf8;
    const U32 bytes = NUREX_LITERAL(node).match_length;
    const U8 *p = (const U8 *)fold->tree->literals + NUREX_OFFSET(node);
    const U8 * const end = p + bytes;
    UV *text = (UV *)nurex_fold_alloc(fold, bytes * sizeof(UV));
    U32 length = 0;
    while (p < end) {
        STRLEN len = 1;
        text[length++] = utf8 ? valid_utf8_to_uv(p, &len) : *p;
        p += len;
    }
    term->kind = NU_FOLD_RUN;
    term->text = text;
    term->length = length;
}

/* Append an alternative for each way to go through a repeat of 'words', in
 * the order in which the matcher would try them. 'picks' has the ones for the
 * first 'depth' turns. */
static void
S_nurex_fold_write_out_turns(pTHX_ nurex_fold *fold, nurex_fold_term *choice,
                             const nurex_fold_term *repeat,
                             const nurex_fold_term **words, U32 count,
                             const nurex_fold_term **picks, U32 depth)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_WRITE_OUT_TURNS;

    for (int more = !repeat->lazy; more >= 0 && more <= 1;
         more += repeat->lazy ? 1 : -1)
    {
        if (more) {
            for (U32 i = 0; depth < repeat->max && i < count && !fold->full; i++) {
                picks[depth] = words[i];
                nurex_fold_write_out_turns(fold, choice, repeat, words, count,
                                           picks, depth + 1);
            }
        }
        else if (depth >= repeat->min) {
            nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            for (U32 i = 0; i < depth; i++) {
                if (picks[i]->kind == NU_FOLD_RUN)
                    nurex_fold_append_text(fold, &arm->body, picks[i]->text,
                                           picks[i]->length, 1);
                else if (!nurex_fold_copy_classes(fold, &arm->body, picks[i], NULL))
                    return;     /* The sequence stays as it was */
            }
            nurex_fold_append(&choice->body, arm);
        }
    }
}

/* Where the count of a repeat is one of folded letters, append a class as
 * often as it says, so that [^a]{2} can match a sharp s as [^a][^a] does.
 * S_nurex_plan_fold_class_runs() then finds the characters that the classes
 * share. A class with words of its own is a choice of those and the rest, and
 * its turns are too. The result is false if the repeat is to be kept. */
static bool
S_nurex_fold_write_out_class(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                             const nurex_fold_term *repeat)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_WRITE_OUT_CLASS;

    const nurex_fold_term *one = nurex_fold_only(&repeat->body);
    if (!fold->tree->features.fold_class_counts || fold->has_then || !one
        || repeat->max < 2 || repeat->max > NUREX_FOLD_WRITE_OUT)
        return false;

    const nurex_fold_term *words[NUREX_FOLD_WRITE_OUT_ARMS];
    U32 count = 0;
    bool has_class = false;
    nurex_fold_term *arm = one->kind == NU_FOLD_CHOICE ? one->body.first : NULL;
    do {
        if (arm) {
            for (nurex_fold_term *part = arm->body.first; part; part = part->next)
                nurex_fold_read_plain(fold, part);
            nurex_fold_join(fold, &arm->body);
        }
        const nurex_fold_term *word = arm ? nurex_fold_only(&arm->body) : one;
        if (!word || count == C_ARRAY_LENGTH(words))
            return false;
        if (word->kind == NU_FOLD_CLASS && word->set->folded_letters)
            has_class = true;
        else if (word->kind != NU_FOLD_RUN)
            return false;
        words[count++] = word;
        arm = arm ? arm->next : NULL;
    } while (arm);

    U32 ways = repeat->min ? 0 : 1, turns = 1;
    for (U32 i = 1; i <= repeat->max && ways <= NUREX_FOLD_WRITE_OUT_ARMS; i++) {
        turns *= count;
        if (i >= repeat->min)
            ways += turns;
        if (turns > NUREX_FOLD_WRITE_OUT_ARMS)
            return false;
    }
    const nurex_fold_edge first = nurex_fold_edge_of(one, false);
    const nurex_fold_edge last = nurex_fold_edge_of(one, true);
    if (!has_class || ways > NUREX_FOLD_WRITE_OUT_ARMS
        || !nurex_fold_meet(&last, &first))
        return false;

    fold->changed = true;
    const nurex_fold_term *picks[NUREX_FOLD_WRITE_OUT];
    nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
    nurex_fold_write_out_turns(fold, choice, repeat, words, count, picks, 0);
    if (ways == 1 && !fold->full)
        nurex_fold_append_all(list, &choice->body.first->body);
    else
        nurex_fold_append(list, choice);
    return true;
}

/* Read the children of a sequence. */
static void
S_nurex_fold_read(pTHX_ nurex_fold *fold, nurex_node *sequence,
                  nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_READ;

    for (nurex_node *node = sequence->first_child; node; node = node->next) {
        if (!node->quantified) {
            nurex_fold_read_atom(fold, node, list);
            continue;
        }
        /* A group that forgets its captures at each turn, and a repeat
         * that matches nothing, stay whole. */
        if (!node->repeat_max || node->repeat_min > node->repeat_max
            || (node->clear_captures && node->last_capture > node->capture_floor))
        {
            const bool changed = fold->changed;
            nurex_fold_inside(fold, node);
            fold->changed = changed;
            nurex_fold_term *term = nurex_fold_term(fold, NU_FOLD_NODE, node);
            term->whole = true;
            nurex_fold_append(list, term);
            continue;
        }
        nurex_fold_term *repeat = nurex_fold_term(fold, NU_FOLD_REPEAT, node);
        repeat->min = node->repeat_min;
        repeat->max = node->repeat_max;
        repeat->lazy = node->quantifier_mode == NU_LAZY;
        nurex_fold_read_atom(fold, node, &repeat->body);
        nurex_fold_term *atomic = NULL;
        if (node->quantifier_mode == NU_POSSESSIVE)
            /* x++ is (?>x+). */
            atomic = nurex_fold_term(fold, NU_FOLD_CUT, node);
        nurex_fold_list *to = atomic ? &atomic->body : list;
        if (!nurex_fold_write_out_class(fold, to, repeat))
            nurex_fold_append(to, repeat);
        if (atomic)
            nurex_fold_append(list, atomic);
    }
}

/* Letters next to each other are one run. */
static void
S_nurex_fold_join(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_JOIN;

    for (nurex_fold_term *term = list->first; term; term = term->next) {
        if (term->kind != NU_FOLD_RUN)
            continue;
        U32 length = term->length;
        nurex_fold_term *after = term->next;
        for (; after && after->kind == NU_FOLD_RUN; after = after->next)
            length += after->length;
        if (after == term->next)
            continue;
        UV *text = (UV *)nurex_fold_alloc(fold, length * sizeof(UV));
        UV *to = text;
        for (nurex_fold_term *run = term; run != after; run = run->next) {
            Copy(run->text, to, run->length, UV);
            to += run->length;
        }
        term->text = text;
        term->length = length;
        term->written_class = false;
        term->next = after;
        if (!after)
            list->last = term;
    }
}

/* If a term is a repeat of one letter that can be followed by itself in
 * a fold, store the letter. */
static bool
S_nurex_fold_repeated(const nurex_fold_term *term, UV *letter)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_REPEATED;

    if (term->kind != NU_FOLD_REPEAT)
        return false;
    const nurex_fold_term *run = nurex_fold_only(&term->body);
    if (!run || run->kind != NU_FOLD_RUN || run->length != 1
        || run->text[0] == LATIN_SMALL_LETTER_SHARP_S
        || !nurex_fold_pair(run->text[0], run->text[0]))
        return false;
    *letter = run->text[0];
    return true;
}

/* Whether a repeat of one letter with these counts is written out, a loop
 * up to its minimum. Any other matches its letters one by one, so it must
 * not take in a literal. In sss{0,20} the ss can match a sharp s only as
 * long as it stays by itself. */
static bool
S_nurex_fold_counts(U32 min, U32 max)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_COUNTS;

    return (max == REG_INFTY ? min : max) <= NUREX_FOLD_WRITE_OUT;
}

/* Add to both counts of a repeat, unless it would not be written out. */
static bool
S_nurex_fold_add_count(nurex_fold_term *repeat, U32 min, U32 max)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ADD_COUNT;

    if (repeat->min >= REG_INFTY - min)
        return false;
    min += repeat->min;
    if (repeat->max == REG_INFTY || max == REG_INFTY)
        max = REG_INFTY;
    else if (repeat->max >= REG_INFTY - max)
        return false;
    else
        max += repeat->max;
    if (!nurex_fold_counts(min, max))
        return false;
    repeat->min = min;
    repeat->max = max;
    return true;
}

/* One class beside a star over the same letters is a plus. The class
 * being absorbed cannot contain a capture or take a multi-letter word. */
static bool
S_nurex_fold_absorb_class(pTHX_ nurex_fold_term *repeat, const nurex_fold_term *atom)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ABSORB_CLASS;

    if (repeat->kind != NU_FOLD_REPEAT || repeat->min
        || repeat->max != REG_INFTY || atom->kind != NU_FOLD_CLASS)
        return false;
    const nurex_fold_term *body = nurex_fold_only(&repeat->body);
    if (!body || body->kind != NU_FOLD_CLASS)
        return false;
    const resolved_regclass *a = atom->set, *b = body->set;
    if (!a->folded_letters || !b->folded_letters
        || a->invert != b->invert || cBOOL(a->utf8_only) != cBOOL(b->utf8_only)
        || !invlistEQ_(a->codepoints, b->codepoints, false)
        || (a->utf8_only && !invlistEQ_(a->utf8_only, b->utf8_only, false)))
        return false;
    repeat->min = 1;
    return true;
}

/* A repeat takes in the same letter beside it, ss+ as s{2,}, and two
 * repeats of it are one, s+s+ as s{2,}. Letters that can be in a fold
 * with what is on their other side stay: in s+sst the t can need both. */
static void
S_nurex_fold_absorb(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ABSORB;

    /* From the right, so that a repeat takes what follows it before
     * what comes before it. */
    U32 count = 0;
    for (nurex_fold_term *term = list->first; term; term = term->next)
        count++;
    if (count < 2)
        return;
    nurex_fold_term **terms = (nurex_fold_term **)
                              nurex_fold_alloc(fold, count * sizeof(*terms));
    count = 0;
    for (nurex_fold_term *term = list->first; term; term = term->next)
        terms[count++] = term;

    nurex_fold_term *rest = terms[count - 1];
    for (U32 i = count - 1; i-- > 0; ) {
        nurex_fold_term *term = terms[i];
        UV letter, other;
        if (rest && S_nurex_fold_absorb_class(aTHX_ term, rest)) {
            rest = rest->next;
            fold->changed = true;
        }
        else if (rest && S_nurex_fold_absorb_class(aTHX_ rest, term)) {
            fold->changed = true;
            continue;
        }
        else if (rest && rest->kind == NU_FOLD_RUN && nurex_fold_repeated(term, &letter)) {
            U32 n = 0;
            while (n < rest->length && rest->text[n] == letter)
                n++;
            if (n && (n == rest->length || !nurex_fold_pair(letter, rest->text[n]))
                && nurex_fold_add_count(term, n, n))
            {
                rest->text += n;
                rest->length -= n;
                if (!rest->length)
                    rest = rest->next;
                fold->changed = true;
            }
        }
        else if (rest && term->kind == NU_FOLD_RUN
                 && nurex_fold_repeated(rest, &letter))
        {
            U32 left = term->length;
            while (left && term->text[left - 1] == letter)
                left--;
            const U32 n = term->length - left;
            if (n && (!left || !nurex_fold_pair(term->text[left - 1], letter))
                && nurex_fold_add_count(rest, n, n))
            {
                term->length = left;
                fold->changed = true;
                if (!left)
                    continue;
            }
        }
        else if (rest && nurex_fold_repeated(term, &letter)
                 && nurex_fold_repeated(rest, &other) && letter == other
                 && term->lazy == rest->lazy
                 && nurex_fold_add_count(term, rest->min, rest->max))
        {
            rest = rest->next;
            fold->changed = true;
        }
        term->next = rest;
        rest = term;
    }

    list->first = list->last = rest;
    while (list->last && list->last->next)
        list->last = list->last->next;
}

/* Add the letter and every character that folds to it alone. A byte
 * pattern under /d has only ASCII letters here. */
static SV *
S_nurex_fold_add_letter(pTHX_ SV *set, UV letter)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ADD_LETTER;

    U32 from;
    const U32 *rest;
    const Size_t count = inverse_folds_(letter, &from, &rest);
    set = add_cp_to_invlist(set, letter);
    for (Size_t i = 0; i < count; i++)
        set = add_cp_to_invlist(set, i ? rest[i - 1] : from);
    return set;
}

/* Whether a class has all of those, and joins the letter to others in the
 * loop as an alternative does. */
static bool
S_nurex_fold_has_letter(pTHX_ const nurex_fold_term *term, UV letter)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_HAS_LETTER;

    const U32 id = nurex_fold_letter(letter);
    if (id != NUREX_FOLD_NO_LETTER && !NUREX_FOLD_HAS(term->letters, id))
        return false;
    const resolved_regclass * const resolved = term->set;
    SV * const set = resolved->folded_letters ? resolved->folded_letters
                                             : resolved->codepoints;
    if (!invlist_contains_cp_(set, letter))
        return false;
    if (resolved->folded_letters && letter <= U8_MAX
        && cBOOL(invlist_contains_cp_(resolved->codepoints, letter))
           == resolved->invert)
        return false;
    U32 from;
    const U32 *rest;
    const Size_t count = inverse_folds_(letter, &from, &rest);
    for (Size_t i = 0; i < count; i++) {
        if (!invlist_contains_cp_(set, i ? rest[i - 1] : from))
            return false;
    }
    return true;
}

/* Whether a class has the members of another and all of its letters. */
static bool
S_nurex_fold_has_class(pTHX_ const nurex_fold_term *term,
                       const nurex_fold_term *other)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_HAS_CLASS;

    for (U32 i = 0; i < MULTI_CHAR_FOLD_WORDS; i++) {
        if (other->letters[i] & ~term->letters[i])
            return false;
    }
    return !term->set->utf8_only && !other->set->utf8_only
        && term->set->invert == other->set->invert
        && invlistEQ_(term->set->codepoints, other->set->codepoints, false);
}

/* The next character after 'at' in Multi_char_folds[] that has more than
 * 'over' letters, all of them among these. */
static U32
S_nurex_fold_next_gain(const U32 *letters, U32 over, U32 at)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_NEXT_GAIN;

    for (; at < C_ARRAY_LENGTH(Multi_char_folds); at++) {
        U32 count = 0;
        while (count < 3 && Multi_char_folds[at][count + 1] != NUREX_FOLD_NO_LETTER
               && NUREX_FOLD_HAS(letters, Multi_char_folds[at][count + 1]))
            count++;
        if (count > over && (count == 3 || Multi_char_folds[at][count + 1]
                                               == NUREX_FOLD_NO_LETTER))
            break;
    }
    return at;
}

#define NUREX_FOLD_GAINS(letters, over) \
    (nurex_fold_next_gain(letters, over, 0) < C_ARRAY_LENGTH(Multi_char_folds))

/* A class of these characters, some of which count only for a UTF-8
 * subject. The caller gives up both lists. */
static nurex_fold_term *
S_nurex_fold_new_class(pTHX_ nurex_fold *fold, SV *codepoints, SV *utf8_only)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_NEW_CLASS;

    resolved_regclass *set =
        (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*set));
    Zero(set, 1, resolved_regclass);
    SAVEFREESV(codepoints);
    if (utf8_only)
        SAVEFREESV(utf8_only);
    set->codepoints = codepoints;
    set->utf8_only = utf8_only;
    set->depends = cBOOL(utf8_only);
    set->has_single_chars = true;
    nurex_fold_term *term = nurex_fold_term(fold, NU_FOLD_CLASS, NULL);
    term->set = set;
    term->new_set = true;
    return term;
}

/* Add entry i of Multi_char_folds[] to the members of a class. Under /d the
 * matcher does not take a sharp s for ss in a byte subject, so there it
 * goes with the characters that count only for a UTF-8 one. */
static void
S_nurex_fold_add_multi(pTHX_ const nurex_fold *fold, U32 i, SV **codepoints,
                       SV **utf8_only)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_ADD_MULTI;

    const UV cp = Multi_char_folds[i][0];
    if (cp > U8_MAX || !fold->depends)
        *codepoints = add_cp_to_invlist(*codepoints, cp);
    else if (!invlist_contains_cp_(*codepoints, cp))
        *utf8_only = add_cp_to_invlist(*utf8_only, cp);
}

static SV *
S_nurex_fold_byte_members(pTHX_ const resolved_regclass *set)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BYTE_MEMBERS;

    SV *bytes = invlist_clone(set->codepoints, NULL);
    SAVEFREESV(bytes);
    if (set->invert)
        invlist_invert_(bytes);
    return bytes;
}

/* The class with the characters whose fold is more than 'over' letters,
 * all in it. With 'only', those characters alone. */
static nurex_fold_term *
S_nurex_fold_gain(pTHX_ nurex_fold *fold, const nurex_fold_term *term,
                  U32 over, bool only)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_GAIN;

    const resolved_regclass *set = term->set;
    if (!only && fold->depends && set->folded_letters) {
        SV *wide = invlist_clone(set->folded_letters, NULL);
        SAVEFREESV(wide);
        for (U32 i = nurex_fold_next_gain(term->letters, over, 0);
             i < C_ARRAY_LENGTH(Multi_char_folds);
             i = nurex_fold_next_gain(term->letters, over, i + 1))
            wide = add_cp_to_invlist(wide, Multi_char_folds[i][0]);

        SV *bytes = S_nurex_fold_byte_members(aTHX_ set);
        resolved_regclass *with =
            (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*with));
        Zero(with, 1, resolved_regclass);
        if (!S_nurex_encode_fold_class(aTHX_ with, wide, bytes))
            return (nurex_fold_term *)term;
        nurex_fold_term *gained = nurex_fold_term(fold, NU_FOLD_CLASS, term->node);
        gained->set = with;
        gained->new_set = true;
        return gained;
    }

    SV *codepoints = only ? new_invlist_(4) : invlist_clone(set->codepoints, NULL);
    SV *utf8_only = only || !set->utf8_only ? NULL
                                            : invlist_clone(set->utf8_only, NULL);
    for (U32 i = nurex_fold_next_gain(term->letters, over, 0);
         i < C_ARRAY_LENGTH(Multi_char_folds);
         i = nurex_fold_next_gain(term->letters, over, i + 1))
        nurex_fold_add_multi(fold, i, &codepoints, &utf8_only);
    nurex_fold_term *gained = nurex_fold_new_class(fold, codepoints, utf8_only);
    if (!only) {
        resolved_regclass *with = (resolved_regclass *)gained->set;
        with->flags = set->flags;
        with->depends |= set->depends;
        gained->node = term->node;
    }
    return gained;
}

/* Make a node one for a class that the rules made. */
static void
S_nurex_fold_set_class(pTHX_ const nurex_fold *fold, nurex_node *node,
                       const resolved_regclass *set)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_SET_CLASS;

    struct nurex_tree *tree = fold->tree;
    node->kind = NU_SET;
    node->op = 0;
    node->literal_form = NU_LITERAL_CLASS;
    NUREX_TEXT(node).class_flags = RXf_PMf_FOLD;
    set_regex_charset(&NUREX_TEXT(node).class_flags,
                      fold->depends ? REGEX_DEPENDS_CHARSET : REGEX_UNICODE_CHARSET);
    if (set->folded_letters) {
        node->fold_classes = true;
        node->fold_charset = fold->depends ? REGEX_DEPENDS_CHARSET
                                           : REGEX_UNICODE_CHARSET;
    }
    NUREX_SET_ID(node) = nurex_add_class(tree);
    tree->classes[NUREX_SET_ID(node)] = *set;
}

/* Store the two /d sets using the ANYOFD representation, which can add
 * members only to the UTF-8 set. If the byte set is the wider one, store
 * the complements and invert the result. Code points above 255 need
 * only be in the set for UTF-8 subjects. */
static bool
S_nurex_encode_fold_class(pTHX_ resolved_regclass *set, SV *wide, SV *bytes)
{
    PERL_ARGS_ASSERT_NUREX_ENCODE_FOLD_CLASS;

    set->folded_letters = wide;
    set->has_single_chars = cBOOL(invlist_len_(wide));
    if (!bytes) {
        set->codepoints = wide;
        return true;
    }

    SV *to_add = NULL, *to_remove = NULL;
    invlist_subtract_(wide, bytes, &to_add);
    invlist_intersection_(to_add, PL_Latin1, &to_add);
    SAVEFREESV(to_add);
    invlist_subtract_(bytes, wide, &to_remove);
    invlist_intersection_(to_remove, PL_Latin1, &to_remove);
    SAVEFREESV(to_remove);
    if (invlist_len_(to_remove)) {
        if (invlist_len_(to_add))
            return false;
        invlist_union_(wide, to_remove, &set->codepoints);
        invlist_invert_(set->codepoints);
        set->invert = true;
        set->utf8_only = to_remove;
    }
    else {
        invlist_subtract_(wide, to_add, &set->codepoints);
        if (invlist_len_(to_add))
            set->utf8_only = to_add;
    }
    SAVEFREESV(set->codepoints);
    set->depends = cBOOL(set->utf8_only);
    return true;
}

/* Class syntax has already applied Perl's rules for ranges and case
 * insensitivity. To read folded letters, use the resolved membership of
 * the canonical letter throughout each simple fold's closure. */
static SV *
S_nurex_fold_letter_members(pTHX_ SV *members, SV *longer, U8 flags)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LETTER_MEMBERS;

    SV *foldable = invlist_clone(PL_in_some_fold, NULL);
    SV *add = NULL, *remove = NULL;
    UV start, end;
    invlist_iterinit(foldable);
    while (invlist_iternext(foldable, &start, &end)) {
        for (UV cp = start; cp <= end; cp++) {
            if (invlist_contains_cp_(longer, cp))
                continue;
            U8 text[UTF8_MAXBYTES_CASE + 1];
            STRLEN len;
            const UV letter = fold_for_compiling(cp, text, &len, flags);
            if (letter == cp)
                continue;
            const bool had = cBOOL(invlist_contains_cp_(members, cp));
            const bool has = cBOOL(invlist_contains_cp_(members, letter));
            if (had != has) {
                if (has)
                    add = add_cp_to_invlist(add, cp);
                else
                    remove = add_cp_to_invlist(remove, cp);
            }
        }
    }
    SvREFCNT_dec_NN(foldable);
    if (remove) {
        invlist_subtract_(members, remove, &members);
        SvREFCNT_dec_NN(remove);
    }
    if (add) {
        invlist_union_(members, add, &members);
        SvREFCNT_dec_NN(add);
    }
    return members;
}

/* Under /aa, some characters whose Unicode fold is longer have a
 * one-letter fold and remain eligible for a named set or a dot. */
static SV *
S_nurex_restricted_longer_folds(pTHX)
{
    SV *longer = sv_2mortal(new_invlist_(16));
    const UV *ranges = invlist_array(PL_HasMultiCharFold);
    const UV len = invlist_len_(PL_HasMultiCharFold);
    for (UV i = 0; i + 1 < len; i += 2) {
        for (UV cp = ranges[i]; cp < ranges[i + 1]; cp++) {
            U8 folded[UTF8_MAXBYTES_CASE + 1];
            STRLEN bytes;
            fold_for_compiling(cp, folded, &bytes,
                               FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII);
            if (bytes > UTF8SKIP(folded))
                longer = add_cp_to_invlist(longer, cp);
        }
    }
    return longer;
}

/* In a scoped class one iteration reads one folded letter. Characters
 * whose fold is longer can be added later by the rules for repeated or
 * adjacent classes. Use the resolved class for its single-letter members. */
static void
S_nurex_project_fold_classes(pTHX_ struct nurex_tree *tree)
{
    PERL_ARGS_ASSERT_NUREX_PROJECT_FOLD_CLASSES;

    nurex_fold fold = { .tree = tree };
    SV *longer_aa = NULL;
    for (U32 i = 0; i < tree->count; i++) {
        nurex_node *node = tree->nodes[i];
        if (!node->fold_classes || node->fold_charset == REGEX_LOCALE_CHARSET)
            continue;
        const bool aa = node->fold_charset == REGEX_ASCII_MORE_RESTRICTED_CHARSET;

        nurex_edge edge = { .kind = NU_EDGE_UNKNOWN };
        SV *written = NULL;
        U8 flags = 0;
        if (node->kind == NU_CLASS) {
            if (node->op != REG_ANY && node->op != SANY)
                continue;
            edge.codepoints = sv_2mortal(node->op == REG_ANY
                ? add_cp_to_invlist(NULL, '\n')
                : add_range_to_invlist_(NULL, 0, UV_MAX));
            edge.invert = node->op == REG_ANY;
        }
        else if (node->kind == NU_SET) {
            const resolved_regclass *set = &tree->classes[NUREX_SET_ID(node)];
            if (set->locale || set->posixl || set->locale_only
                || set->runtime_defns || set->multi_matches || !set->codepoints
                || (aa && set->folded_letters))
                continue;
            written = set->letters;
            edge.codepoints = set->codepoints;
            edge.invert = set->invert;
            if (set->utf8_only) {
                edge.codepoints = NULL;
                invlist_union_(set->codepoints, set->utf8_only, &edge.codepoints);
                sv_2mortal(edge.codepoints);
                edge.narrow = set->codepoints;
                edge.narrow_invert = set->invert;
            }
            if (set->depends && (set->flags & ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared)) {
                edge.narrow = NULL;
                invlist_union_(set->codepoints, PL_UpperLatin1, &edge.narrow);
                sv_2mortal(edge.narrow);
                edge.narrow_invert = set->invert;
            }
            if (!set->depends)
                flags = set->flags & ANYOF_WARN_SUPER__shared;
        }
        else if (!nurex_class_edge(tree, node, &edge))
            continue;

        if (aa && !longer_aa)
            longer_aa = S_nurex_restricted_longer_folds(aTHX);
        SV *longer = aa ? longer_aa : PL_HasMultiCharFold;
        const U8 fold_flags = FOLD_FLAGS_FULL | (aa ? FOLD_FLAGS_NOMIX_ASCII : 0);
        SV *members = NULL;
        if (edge.invert)
            invlist_union_(edge.codepoints, longer, &members);
        else
            invlist_subtract_(edge.codepoints, longer, &members);
        if (edge.invert)
            invlist_invert_(members);
        members = nurex_fold_letter_members(members, longer, fold_flags);
        SAVEFREESV(members);
        fold.depends = node->fold_charset == REGEX_DEPENDS_CHARSET
                     && !tree->utf8 && !tree->promote_unicode;
        SV *bytes = NULL;
        if (fold.depends) {
            bytes = invlist_clone(NUREX_EDGE_LIST(&edge, true), NULL);
            SAVEFREESV(bytes);
            if (NUREX_EDGE_INVERT(&edge, true))
                invlist_invert_(bytes);
            if (written) {
                SV *words = NULL;
                invlist_intersection_(written, PL_HasMultiCharFold, &words);
                invlist_subtract_(bytes, words, &bytes);
                SvREFCNT_dec_NN(words);
            }
        }
        resolved_regclass set = { .letters = written, .flags = flags };
        if (S_nurex_encode_fold_class(aTHX_ &set, members, bytes)) {
            nurex_fold_set_class(&fold, node, &set);
            if (aa) {
                node->fold_charset = REGEX_ASCII_MORE_RESTRICTED_CHARSET;
                set_regex_charset(&NUREX_TEXT(node).class_flags,
                                  REGEX_ASCII_MORE_RESTRICTED_CHARSET);
            }
        }
    }
}

/* A loop of one letter or class that gains characters is the same node with
 * another class. Change it where it is if no other rule was used, so that
 * the sequence does not have to be written again. */
static bool
S_nurex_fold_gain_in_place(pTHX_ nurex_fold *fold, const nurex_fold_term *repeat,
                           const nurex_fold_term *gained)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_GAIN_IN_PLACE;

    struct nurex_tree *tree = fold->tree;
    const nurex_fold_term *only = nurex_fold_only(&repeat->body);
    nurex_node *node = only->node;
    if (fold->changed || !node || node != repeat->node)
        return false;
    if (node->kind == NU_LITERAL)
        nurex_fold_set_class(fold, node, gained->set);
    else if (node->kind == NU_SET && !only->new_set)
        tree->classes[NUREX_SET_ID(node)] = *gained->set;
    else
        return false;
    return true;
}

/* The class that a letter stands for, or NULL for one whose partners
 * depend on the subject. */
static nurex_fold_term *
S_nurex_fold_letter_class(pTHX_ nurex_fold *fold, UV letter)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LETTER_CLASS;

    if (fold->depends ? !isASCII(letter)
                      : letter == MICRO_SIGN && !fold->tree->utf8)
        return NULL;
    nurex_fold_term *term =
        nurex_fold_new_class(fold, nurex_fold_add_letter(NULL, letter), NULL);
    const U32 i = nurex_fold_letter(letter);
    if (i != NUREX_FOLD_NO_LETTER)
        NUREX_FOLD_ADD(term->letters, i);
    return term;
}

/* Collect the letters and classes that the body of a loop is made of.
 * The result is false if it does anything other than match those, or
 * tries to match nothing before something. 'whole' says that the terms
 * can be all of an iteration. */
static bool
S_nurex_fold_loop_body(pTHX_ nurex_fold *fold, const nurex_fold_list *list,
                       bool whole, nurex_fold_body *body)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LOOP_BODY;

    body->empty = true;
    body->several = false;
    /* A term can be a whole iteration if all others can match nothing. */
    const bool one = nurex_fold_only(list) != NULL;
    U32 solid = 0;
    for (const nurex_fold_term *term = list->first; term; term = term->next)
        solid += !nurex_fold_edge_of(term, false).empty;

    for (nurex_fold_term *term = list->first; term; term = term->next) {
        const bool others = solid > !nurex_fold_edge_of(term, false).empty;
        const bool all = whole && !others;
        bool empty = false;
        body->several |= !one;
        switch (term->kind) {
            case NU_FOLD_RUN:
                body->several |= term->length > 1;
                for (U32 i = 0; i < term->length; i++) {
                    const UV letter = term->text[i];
                    if (fold->depends ? !isASCII(letter)
                                      : letter == MICRO_SIGN && !fold->tree->utf8)
                        return false;
                    nurex_fold_atom *atom = (nurex_fold_atom *)
                        nurex_fold_alloc(fold, sizeof(nurex_fold_atom));
                    atom->set = NULL;
                    atom->letter = letter;
                    atom->whole = all && term->length == 1;
                    atom->next = body->atoms;
                    body->atoms = atom;
                }
                break;
            case NU_FOLD_CLASS: {
                /* The only flag of a scoped class is for a warning, and
                 * S_nurex_fold_loop() keeps that. */
                if (term->set->flags && !term->set->folded_letters)
                    return false;
                nurex_fold_atom *atom = (nurex_fold_atom *)
                    nurex_fold_alloc(fold, sizeof(nurex_fold_atom));
                atom->set = term;
                atom->letter = 0;
                atom->whole = all;
                atom->next = body->atoms;
                body->atoms = atom;
                break;
            }
            case NU_FOLD_CHOICE:
                for (const nurex_fold_term *arm = term->body.first; arm; arm = arm->next) {
                    nurex_fold_body inner = { body->atoms, false, false };
                    if (empty || !nurex_fold_loop_body(fold, &arm->body, all, &inner))
                        return false;
                    body->atoms = inner.atoms;
                    body->several |= inner.several;
                    empty = inner.empty;
                }
                break;
            case NU_FOLD_REPEAT: {
                nurex_fold_body inner = { body->atoms, false, false };
                /* An iteration that is one turn of this one. */
                const bool once = all && (term->min <= 1
                    || nurex_fold_list_edge(term->body.first, false).empty);
                if (!nurex_fold_loop_body(fold, &term->body, once, &inner))
                    return false;
                empty = !term->min || inner.empty;
                if (empty && term->lazy)
                    return false;
                body->atoms = inner.atoms;
                body->several |= inner.several || term->max != 1;
                break;
            }
            default:
                return false;
        }
        body->empty &= empty;
    }
    return true;
}

/* A loop in which each letter of the body can be an iteration of its own
 * is a loop over the class of them. (?:s|t)+ is [st]+ and (?:s|as?)* is
 * [sa]*, but (?:s|at)+ stays, since no iteration is an a alone. A lazy
 * loop has to take one letter at a time, as (?:ss|s)+? tries two first.
 *
 * The body can also have classes that were written in the pattern. Their
 * members go into the class, but only the letters beside them can match a
 * character together. (?:s|[tu])+ matches a sharp s and not U+FB06. In
 * (?:[s-u]|st|f)+ the st can match that, which the class would not, so
 * the loop stays as it is. */
static bool
S_nurex_fold_loop(pTHX_ nurex_fold *fold, nurex_fold_term *repeat)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LOOP;

    const nurex_fold_term *only = nurex_fold_only(&repeat->body);
    if (only && (only->kind == NU_FOLD_CLASS || only->kind == NU_FOLD_RUN))
        return false;
    nurex_fold_body body = { NULL, false, false };
    if (!nurex_fold_loop_body(fold, &repeat->body, true, &body)
        || (repeat->lazy && (body.several || body.empty)))
        return false;

    SV *codepoints = NULL, *utf8_only = NULL;
    U32 letters[MULTI_CHAR_FOLD_WORDS] = { 0 };
    UV single = 0;
    bool same = true, any = false;
    for (const nurex_fold_atom *atom = body.atoms; atom; atom = atom->next) {
        if (atom->whole) {
            same = same && !atom->set && (!any || atom->letter == single);
            single = atom->letter;
            any = true;
        }
    }
    if (!any)
        return false;
    for (const nurex_fold_atom *atom = body.atoms; atom; atom = atom->next) {
        if (atom->whole)
            continue;
        const nurex_fold_atom *as = body.atoms;
        for (; as; as = as->next) {
            if (!as->whole)
                continue;
            if (atom->set ? as->set && nurex_fold_has_class(as->set, atom->set)
                          : as->set ? nurex_fold_has_letter(as->set, atom->letter)
                                    : as->letter == atom->letter)
                break;
        }
        if (!as)
            return false;
    }

    nurex_fold_list list = { NULL, NULL };
    if (same) {
        if (!nurex_fold_pair(single, single)
            || !nurex_fold_counts(body.empty ? 0 : repeat->min, repeat->max))
            return false;
        nurex_fold_append_text(fold, &list, &single, 1, 1);
    }
    else {
        bool scoped = false, super = false;
        U8 flags = 0;
        for (const nurex_fold_atom *atom = body.atoms; atom; atom = atom->next) {
            if (!atom->whole)
                continue;
            if (atom->set) {
                scoped |= cBOOL(atom->set->set->folded_letters);
                flags |= atom->set->set->flags;
                super |= !atom->set->set->flags
                         && invlist_highest(atom->set->set->codepoints) > PERL_UNICODE_MAX;
                for (U32 i = 0; i < MULTI_CHAR_FOLD_WORDS; i++)
                    letters[i] |= atom->set->letters[i];
            }
            else {
                const U32 i = nurex_fold_letter(atom->letter);
                if (i != NUREX_FOLD_NO_LETTER)
                    NUREX_FOLD_ADD(letters, i);
            }
        }
        if (!NUREX_FOLD_GAINS(letters, 1))
            return false;
        /* A property warns about a code point above Unicode, and must not
         * do so if another alternative can take that first. */
        if (flags && super)
            return false;
        SV *wide = NULL, *bytes = NULL;
        for (const nurex_fold_atom *atom = body.atoms; atom; atom = atom->next) {
            if (!atom->whole)
                continue;
            if (!atom->set) {
                codepoints = nurex_fold_add_letter(codepoints, atom->letter);
                continue;
            }
            const resolved_regclass *set = atom->set->set;
            if (set->folded_letters) {
                invlist_union_(wide, set->folded_letters, &wide);
                if (fold->depends)
                    invlist_union_(bytes, S_nurex_fold_byte_members(aTHX_ set), &bytes);
            }
            else {
                invlist_union_(codepoints, set->codepoints, &codepoints);
                if (set->utf8_only)
                    invlist_union_(utf8_only, set->utf8_only, &utf8_only);
            }
        }
        nurex_fold_term *term;
        if (scoped) {
            if (codepoints)
                invlist_union_(wide, codepoints, &wide);
            if (utf8_only) {
                invlist_union_(wide, utf8_only, &wide);
                SvREFCNT_dec_NN(utf8_only);
            }
            SAVEFREESV(wide);
            if (fold->depends) {
                if (codepoints)
                    invlist_union_(bytes, codepoints, &bytes);
                SAVEFREESV(bytes);
            }
            SvREFCNT_dec(codepoints);
            resolved_regclass *set =
                (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*set));
            Zero(set, 1, resolved_regclass);
            if (!S_nurex_encode_fold_class(aTHX_ set, wide, bytes))
                return false;
            set->flags = flags;
            term = nurex_fold_term(fold, NU_FOLD_CLASS, NULL);
            term->set = set;
            term->new_set = true;
        }
        else
            term = nurex_fold_new_class(fold, codepoints, utf8_only);
        Copy(letters, term->letters, MULTI_CHAR_FOLD_WORDS, U32);
        nurex_fold_append(&list, term);
    }
    repeat->body = list;
    if (body.empty)
        repeat->min = 0;
    return true;
}

/* Make repeats of letters inside each other one repeat, and a loop over a
 * choice of letters a loop over a class, everywhere in a list. */
static void
S_nurex_fold_tidy(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_TIDY;

    /* A class like [\xDF] with no text beside it is a class. */
    nurex_fold_join(fold, list);
    for (nurex_fold_term *term = list->first; term; term = term->next) {
        if (term->kind == NU_FOLD_RUN && term->written_class)
            term->kind = NU_FOLD_NODE;
    }

    nurex_fold_list tidied = { NULL, NULL };
    nurex_fold_term *next;
    for (nurex_fold_term *term = list->first; term; term = next) {
        next = term->next;
        if (term->kind == NU_FOLD_CHOICE) {
            for (nurex_fold_term *arm = term->body.first; arm; arm = arm->next)
                nurex_fold_tidy(fold, &arm->body);
        }
        else if (term->kind == NU_FOLD_CUT)
            nurex_fold_tidy(fold, &term->body);
        else if (term->kind == NU_FOLD_REPEAT) {
            nurex_fold_tidy(fold, &term->body);
            nurex_fold_term *only = nurex_fold_only(&term->body);
            UV letter;
            if (term->max == REG_INFTY) {
                if (nurex_fold_loop(fold, term))
                    fold->changed = true;
            }
            else if (only && only->kind == NU_FOLD_RUN) {
                /* (?:s{2}){2} is ssss. */
                if (term->min == term->max && term->max > 1
                    && term->max <= NUREX_FOLD_WRITE_OUT
                    && nurex_fold_pair(only->text[only->length - 1], only->text[0]))
                {
                    nurex_fold_append_text(fold, &tidied, only->text,
                                           only->length, term->max);
                    fold->changed = true;
                    continue;
                }
            }
            else if (only && nurex_fold_repeated(only, &letter)
                     && (term->min == term->max || term->lazy == only->lazy)
                     && (only->min <= 1 || (only->max == REG_INFTY && term->min))
                     /* (?:s?){2} is s{0,2} and (?:s+){2} is s{2,} */
                     && (!term->min || only->min < REG_INFTY / term->min)
                     && (only->max == REG_INFTY
                         || only->max < REG_INFTY / term->max)
                     && nurex_fold_counts(only->min * term->min,
                                          only->max == REG_INFTY ? REG_INFTY
                                          : only->max * term->max))
            {
                only->min *= term->min;
                if (only->max != REG_INFTY)
                    only->max *= term->max;
                fold->changed = true;
                term = only;
            }
        }
        nurex_fold_append(&tidied, term);
    }
    nurex_fold_join(fold, &tidied);
    nurex_fold_absorb(fold, &tidied);
    *list = tidied;
}

/* Whether a verb is among the terms. It can tell (?:x|) from x?, since
 * (*THEN) goes on with the next alternative. */
static bool
S_nurex_fold_has_verb(const nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_HAS_VERB;

    for (const nurex_fold_term *term = list->first; term; term = term->next) {
        if (term->kind != NU_FOLD_NODE) {
            if (nurex_fold_has_verb(&term->body))
                return true;
            continue;
        }
        const nurex_node *node = term->node;
        for (;;) {
            if (node->kind == NU_VERB)
                return true;
            if (node->first_child) {
                node = node->first_child;
                continue;
            }
            while (node != term->node && !node->next)
                node = node->up;
            if (node == term->node)
                break;
            node = node->next;
        }
    }
    return false;
}

/* Append (?:x|), or (?:|x) for a lazy repeat. */
static void
S_nurex_fold_optional(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                      const nurex_fold_list *body, bool lazy)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_OPTIONAL;

    nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
    nurex_fold_term *some = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
    nurex_fold_term *none = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
    some->body = *body;
    nurex_fold_append(&choice->body, lazy ? none : some);
    nurex_fold_append(&choice->body, lazy ? some : none);
    nurex_fold_append(list, choice);
    fold->changed = true;
}

/* Append a word as often as each count from 'min' to 'max' says, the
 * preferred one first. */
static void
S_nurex_fold_write_out(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                       const nurex_fold_term *repeat, const nurex_fold_term *word)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_WRITE_OUT;

    fold->changed = true;
    if (repeat->min == repeat->max) {
        nurex_fold_append_text(fold, list, word->text, word->length, repeat->min);
        return;
    }
    nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
    for (U32 i = 0; i <= repeat->max - repeat->min; i++) {
        nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
        nurex_fold_append_text(fold, &arm->body, word->text, word->length,
                               repeat->lazy ? repeat->min + i : repeat->max - i);
        nurex_fold_append(&choice->body, arm);
    }
    nurex_fold_append(list, choice);
}

/* Append a repeat to the list as other terms, where that brings letters
 * together. 'prev' is what the terms before it can end with, 'next' what
 * those after it can start with. */
static void
S_nurex_fold_open(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                  nurex_fold_term *repeat, const nurex_fold_edge *prev,
                  const nurex_fold_edge *next)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_OPEN;

    const nurex_fold_edge first = nurex_fold_list_edge(repeat->body.first, false);
    const nurex_fold_edge last = nurex_fold_list_edge(repeat->body.first, true);
    const bool left = nurex_fold_meet(prev, &first);
    const bool right = nurex_fold_meet(&last, next);
    const bool across = !repeat->min && nurex_fold_meet(prev, next);
    nurex_fold_term *run = nurex_fold_only(&repeat->body);
    if (run && run->kind != NU_FOLD_RUN)
        run = NULL;

    /* Whether to make a repeat that can match nothing a choice between
     * at least one and none. */
    bool optional = across;
    if (repeat->max == 1) {
        if (!repeat->min && (left || right || across)
            && !nurex_fold_has_verb(&repeat->body))
            nurex_fold_optional(fold, list, &repeat->body, repeat->lazy);
        else if (repeat->min && !(repeat->node && repeat->node->postponed))
            nurex_fold_append_all(list, &repeat->body);
        else
            nurex_fold_append(list, repeat);
        return;
    }

    if (run && nurex_fold_meet(&last, &first)) {
        if (repeat->max != REG_INFTY) {
            if (repeat->max <= NUREX_FOLD_WRITE_OUT)
                nurex_fold_write_out(fold, list, repeat, run);
            else
                nurex_fold_append(list, repeat);
            return;
        }
        if (run->length > 1) {
            /* (?:ts)+ is t(?:st)*s. Cut the word where its two parts
             * cannot join, or the same would come up again. */
            U32 cut = 1;
            while (cut < run->length
                   && nurex_fold_pair(run->text[cut - 1], run->text[cut]))
                cut++;
            if (cut == run->length)
                optional = false;
            else if (!repeat->min)
                optional = true;
            else {
                nurex_fold_append_text(fold, list, run->text, cut, 1);
                UV *turned = (UV *)nurex_fold_alloc(fold, run->length * sizeof(UV));
                Copy(run->text + cut, turned, run->length - cut, UV);
                Copy(run->text, turned + run->length - cut, cut, UV);
                nurex_fold_append(list, repeat);
                nurex_fold_append_text(fold, list, run->text + cut,
                                       run->length - cut, 1);
                run->text = turned;
                repeat->min--;
                fold->changed = true;
                return;
            }
        }
    }
    else if (run) {
        if (!repeat->min)
            optional = left || right || across;
        else if (left || right) {
            /* One that can only join what is beside it gives up an
             * iteration on that side. */
            if (left)
                nurex_fold_append_text(fold, list, run->text, run->length, 1);
            repeat->min--;
            if (repeat->max != REG_INFTY)
                repeat->max--;
            nurex_fold_append(list, repeat);
            if (!left)
                nurex_fold_append_text(fold, list, run->text, run->length, 1);
            fold->changed = true;
            return;
        }
    }

    if (optional && !first.empty && !nurex_fold_has_verb(&repeat->body)) {
        nurex_fold_list body = { NULL, NULL };
        repeat->min = 1;
        nurex_fold_append(&body, repeat);
        nurex_fold_optional(fold, list, &body, repeat->lazy);
        return;
    }
    nurex_fold_append(list, repeat);
}

/* Open every repeat of a list that has something to join. */
static void
S_nurex_fold_open_all(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_OPEN_ALL;

    nurex_fold_edge prev;
    Zero(&prev, 1, nurex_fold_edge);
    nurex_fold_list opened = { NULL, NULL };
    nurex_fold_term *after;
    for (nurex_fold_term *term = list->first; term; term = after) {
        after = term->next;
        const nurex_fold_edge last = nurex_fold_edge_of(term, true);
        if (term->kind == NU_FOLD_REPEAT && !term->bridge_considered) {
            const nurex_fold_edge next = nurex_fold_list_edge(after, false);
            nurex_fold_open(fold, &opened, term, &prev, &next);
        }
        else
            nurex_fold_append(&opened, term);
        prev = nurex_fold_before(last, &prev);
    }
    nurex_fold_join(fold, &opened);
    *list = opened;
}

/* [st]s is (?:s|[t])s. Give each letter of a class that can join the run
 * beside it an alternative of its own, and leave the others a class. */
static void
S_nurex_fold_open_classes(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_OPEN_CLASSES;

    nurex_fold_list opened = { NULL, NULL };
    nurex_fold_term *after;
    const nurex_fold_term *prior = NULL, *previous = NULL;
    for (nurex_fold_term *term = list->first; term;
         prior = previous, previous = term, term = after)
    {
        after = term->next;
        const UV *before = previous && previous->kind == NU_FOLD_RUN
                           ? &previous->text[previous->length - 1] : NULL;
        const UV *behind = after && after->kind == NU_FOLD_RUN ? after->text : NULL;
        nurex_fold_term *choice = NULL;
        SV *taken = NULL;
        U32 removed[MULTI_CHAR_FOLD_WORDS] = { 0 };

        if (term->kind == NU_FOLD_CLASS && !term->bridge_considered)
        {
            const bool scoped = cBOOL(term->set->folded_letters);
            if (scoped && fold->has_then) {
                before = behind = NULL;
            }
            else if (scoped) {
                /* Fixed stretches use the class-run planner. Open the
                 * class here only if the literal may also have to move
                 * into a choice or repeat on its other side. */
                if (before && prior
                    && !(after && after->kind == NU_FOLD_CLASS && after->set->folded_letters)
                    && (prior->kind == NU_FOLD_CHOICE
                                        || prior->kind == NU_FOLD_REPEAT))
                {
                    const nurex_fold_edge last = nurex_fold_edge_of(prior, true);
                    const nurex_fold_edge first = nurex_fold_edge_of(previous, false);
                    if (!nurex_fold_meet(&last, &first))
                        before = NULL;
                }
                else
                    before = NULL;

                if (behind && after->next
                    && !(previous && previous->kind == NU_FOLD_CLASS && previous->set->folded_letters)
                    && (after->next->kind == NU_FOLD_CHOICE
                                             || after->next->kind == NU_FOLD_REPEAT))
                {
                    const nurex_fold_edge last = nurex_fold_edge_of(after, true);
                    const nurex_fold_edge first = nurex_fold_list_edge(after->next, false);
                    if (!nurex_fold_meet(&last, &first))
                        behind = NULL;
                }
                else
                    behind = NULL;
            }
            for (U32 i = 0; (before || behind) && i < MULTI_CHAR_FOLD_LETTERS; i++) {
                const UV letter = Multi_char_fold_letters[i];
                if (((scoped || !fold->tree->utf8) && letter > U8_MAX)
                    || !NUREX_FOLD_HAS(term->letters, i)
                    || !((before && nurex_fold_pair(*before, letter))
                         || (behind && nurex_fold_pair(letter, *behind))))
                    continue;
                if (!choice)
                    choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
                nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
                nurex_fold_append_text(fold, &arm->body, &letter, 1, 1);
                nurex_fold_append(&choice->body, arm);
                taken = nurex_fold_add_letter(taken, letter);
                NUREX_FOLD_ADD(removed, i);
            }
        }
        if (!choice) {
            nurex_fold_append(&opened, term);
            continue;
        }

        SAVEFREESV(taken);
        resolved_regclass *set =
            (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*set));
        if (term->set->folded_letters) {
            SV *wide = NULL;
            invlist_subtract_(term->set->folded_letters, taken, &wide);
            SAVEFREESV(wide);
            SV *bytes = NULL;
            if (fold->depends) {
                bytes = S_nurex_fold_byte_members(aTHX_ term->set);
                invlist_subtract_(bytes, taken, &bytes);
            }
            Zero(set, 1, resolved_regclass);
            set->flags = term->set->flags;
            if (!S_nurex_encode_fold_class(aTHX_ set, wide, bytes)) {
                nurex_fold_append(&opened, term);
                continue;
            }
        }
        else {
            SV *left = NULL;
            invlist_subtract_(term->set->codepoints, taken, &left);
            SAVEFREESV(left);
            *set = *term->set;
            set->codepoints = left;
        }
        for (U32 i = 0; i < MULTI_CHAR_FOLD_WORDS; i++)
            term->letters[i] &= ~removed[i];
        if (invlist_len_(set->codepoints) || set->invert
            || set->utf8_only || set->flags)
        {
            term->set = set;
            term->new_set = true;
            nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            nurex_fold_append(&arm->body, term);
            nurex_fold_append(&choice->body, arm);
        }
        nurex_fold_append(&opened, choice);
        fold->changed = true;
    }
    *list = opened;
}

/* How many letters of a run take part in what is moved, from its start
 * or from its end: up to the first place where no fold can go on. Of
 * street in (?:a|s)street that is st. */
static U32
S_nurex_fold_needed(const nurex_fold_term *run, bool last)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_NEEDED;

    U32 n = 1;
    if (last) {
        while (n < run->length
               && nurex_fold_pair(run->text[run->length - n - 1],
                                  run->text[run->length - n]))
            n++;
    }
    else {
        while (n < run->length && nurex_fold_pair(run->text[n - 1], run->text[n]))
            n++;
    }
    return n;
}

/* The emitter transfers the low members of each class to its bitmap.
 * Give each arm a separate list so that it can emit the same members. */
static bool
S_nurex_fold_copy_classes(pTHX_ nurex_fold *fold, nurex_fold_list *body,
                          const nurex_fold_term *part, const nurex_fold_term *end)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_COPY_CLASSES;

    for (; part && part != end; part = part->next) {
        const UV needed = 1
            + (part->set->codepoints ? invlist_len_(part->set->codepoints) : 0)
            + (part->set->utf8_only ? invlist_len_(part->set->utf8_only) : 0);
        if (needed > fold->letters_left) {
            fold->full = true;
            return false;
        }
        fold->letters_left -= (U32)needed;
        resolved_regclass *set = (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*set));
        *set = *part->set;
        if (set->codepoints) {
            set->codepoints = invlist_clone(set->codepoints, NULL);
            SAVEFREESV(set->codepoints);
        }
        if (set->utf8_only) {
            set->utf8_only = invlist_clone(set->utf8_only, NULL);
            SAVEFREESV(set->utf8_only);
        }
        nurex_fold_term *copy = nurex_fold_term(fold, part->kind, part->node);
        *copy = *part;
        copy->set = set;
        copy->new_set = true;
        nurex_fold_append(body, copy);
    }
    return true;
}

/* Move letters into the alternatives beside them, where the two can
 * join. Letters between two choices go into the first that they can join.
 * Then go on with what is inside each term. */
static void
S_nurex_fold_move(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_MOVE;

    nurex_fold_list moved = { NULL, NULL };
    nurex_fold_term *run = NULL;        /* The one before this term */
    nurex_fold_term *head_classes = NULL, *head_last = NULL;
    nurex_fold_term *before_classes = NULL;
    nurex_fold_term *after;
    for (nurex_fold_term *term = list->first; term; term = after) {
        after = term->next;
        if (term->kind == NU_FOLD_RUN) {
            nurex_fold_append(&moved, term);
            run = term;
            continue;
        }
        if (term->kind != NU_FOLD_CHOICE) {
            if (term->kind == NU_FOLD_CUT || term->kind == NU_FOLD_REPEAT)
                nurex_fold_rewrite(fold, &term->body);
            if (!fold->has_then && term->kind == NU_FOLD_CLASS
                && term->set->folded_letters && !term->bridge_considered)
            {
                if (!head_classes || run) {
                    before_classes = moved.last;
                    head_classes = term;
                }
                head_last = term;
            }
            else
                head_classes = NULL;
            nurex_fold_append(&moved, term);
            run = NULL;
            continue;
        }

        const nurex_fold_edge first = nurex_fold_edge_of(term, false);
        const nurex_fold_edge last = nurex_fold_edge_of(term, true);
        nurex_fold_term *tail = after && after->kind == NU_FOLD_RUN ? after : NULL;
        nurex_fold_edge from, to;
        Zero(&from, 1, nurex_fold_edge);
        Zero(&to, 1, nurex_fold_edge);
        if (run)
            from = nurex_fold_edge_of(run, true);
        if (tail)
            to = nurex_fold_edge_of(tail, false);
        const bool across = first.empty && nurex_fold_meet(&from, &to);
        const bool take_run = across || nurex_fold_meet(&from, &first);
        const bool take_tail = across || nurex_fold_meet(&last, &to);
        const U32 head_length = take_run ? nurex_fold_needed(run, true) : 0;
        const U32 tail_length = take_tail ? nurex_fold_needed(tail, false) : 0;

        /* When the whole literal moves, keep the fixed stretch it can
         * share with in the same arm. Otherwise the choice would split
         * the stretch before the class-run planner sees it. */
        if (head_classes && take_run && head_length == run->length) {
            const nurex_fold_edge a = nurex_fold_edge_of(head_last, true);
            const nurex_fold_edge b = nurex_fold_edge_of(run, false);
            if (!nurex_fold_meet(&a, &b))
                head_classes = NULL;
            else if (before_classes) {
                nurex_fold_edge outer = nurex_fold_edge_of(before_classes, true);
                if (outer.empty) {
                    Zero(&outer, 1, nurex_fold_edge);
                    for (const nurex_fold_term *part = moved.first;
                         part != head_classes; part = part->next)
                        outer = nurex_fold_before(nurex_fold_edge_of(part, true), &outer);
                }
                const nurex_fold_edge first_class = nurex_fold_edge_of(head_classes, false);
                if (nurex_fold_meet(&outer, &first_class))
                    head_classes = NULL;
            }
        }
        else
            head_classes = NULL;

        nurex_fold_term *tail_classes = NULL, *after_classes = NULL;
        if (!fold->has_then && take_tail && tail_length == tail->length
            && tail->next && tail->next->kind == NU_FOLD_CLASS)
        {
            const nurex_fold_edge a = nurex_fold_edge_of(tail, true);
            const nurex_fold_edge b = nurex_fold_edge_of(tail->next, false);
            if (nurex_fold_meet(&a, &b)) {
                after_classes = tail->next;
                nurex_fold_term *last_class = NULL;
                while (after_classes && after_classes->kind == NU_FOLD_CLASS
                       && after_classes->set->folded_letters
                       && !after_classes->bridge_considered)
                {
                    last_class = after_classes;
                    after_classes = after_classes->next;
                }
                if (last_class) {
                    const nurex_fold_edge end = nurex_fold_edge_of(last_class, true);
                    const nurex_fold_edge outer = nurex_fold_list_edge(after_classes, false);
                    if (!nurex_fold_meet(&end, &outer))
                        tail_classes = tail->next;
                }
            }
        }

        for (nurex_fold_term *arm = term->body.first; arm; arm = arm->next) {
            nurex_fold_list body = { NULL, NULL };
            if (!nurex_fold_copy_classes(fold, &body, head_classes, run))
                return;
            if (take_run)
                nurex_fold_append_text(fold, &body,
                                       run->text + run->length - head_length,
                                       head_length, 1);
            nurex_fold_append_all(&body, &arm->body);
            if (take_tail)
                nurex_fold_append_text(fold, &body, tail->text, tail_length, 1);
            if (!nurex_fold_copy_classes(fold, &body, tail_classes, after_classes))
                return;
            arm->body = body;
            nurex_fold_rewrite(fold, &arm->body);
        }
        if (take_run) {
            run->length -= head_length;
            fold->changed = true;
        }
        if (head_classes) {
            moved.last = before_classes;
            if (!before_classes)
                moved.first = NULL;
        }
        nurex_fold_append(&moved, term);
        run = NULL;
        head_classes = NULL;
        if (take_tail) {
            tail->text += tail_length;
            tail->length -= tail_length;
            fold->changed = true;
            if (!tail->length)
                after = tail_classes ? after_classes : tail->next;
        }
    }

    /* Drop the runs that have nothing left. */
    *list = moved;
    moved.first = moved.last = NULL;
    for (nurex_fold_term *term = list->first; term; term = after) {
        after = term->next;
        if (term->kind != NU_FOLD_RUN || term->length)
            nurex_fold_append(&moved, term);
    }
    nurex_fold_join(fold, &moved);
    *list = moved;
}

/* Use one character to take the first turns of the repeat on the right.
 * The ordinary arm still uses the original class and repeat. */
static nurex_fold_term *
S_nurex_fold_bridge_arm(pTHX_ nurex_fold *fold, SV *wide, SV *utf8_only,
                        const nurex_fold_term *repeat, const nurex_fold_term *atom)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BRIDGE_ARM;

    nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
    nurex_fold_append(&arm->body, nurex_fold_new_class(fold,
        invlist_clone(wide, NULL), utf8_only ? invlist_clone(utf8_only, NULL) : NULL));
    if (repeat) {
        nurex_fold_term *rest = nurex_fold_term(fold, NU_FOLD_REPEAT, repeat->node);
        nurex_fold_term *body = nurex_fold_term(fold, atom->kind, atom->node);
        *body = *atom;
        if (atom->kind == NU_FOLD_CLASS) {
            resolved_regclass *set =
                (resolved_regclass *)nurex_fold_alloc(fold, sizeof(*set));
            *set = *atom->set;
            set->codepoints = invlist_clone(set->codepoints, NULL);
            SAVEFREESV(set->codepoints);
            if (set->utf8_only) {
                set->utf8_only = invlist_clone(set->utf8_only, NULL);
                SAVEFREESV(set->utf8_only);
            }
            body->set = set;
            body->new_set = true;
        }
        rest->max = REG_INFTY;
        rest->lazy = repeat->lazy;
        rest->bridge_considered = true;
        nurex_fold_append(&rest->body, body);
        nurex_fold_append(&arm->body, rest);
    }
    return arm;
}

/* One character can match across the boundary between two atoms. Each
 * side contributes at least one letter and only a loop contributes two. */
static SV *
S_nurex_fold_bridge_members(pTHX_ const nurex_fold_edge *first,
                            const nurex_fold_edge *last,
                            bool left_loop, bool right_loop)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BRIDGE_MEMBERS;

    SV *members = NULL;
    for (U32 i = 0; i < C_ARRAY_LENGTH(Multi_char_folds); i++) {
        const U32 *row = Multi_char_folds[i];
        if (!NUREX_FOLD_HAS(first->letters, row[1]))
            continue;
        if (row[3] == NUREX_FOLD_NO_LETTER
            ? NUREX_FOLD_HAS(last->letters, row[2])
            : NUREX_FOLD_HAS(last->letters, row[3])
              && ((left_loop && NUREX_FOLD_HAS(first->letters, row[2]))
                  || (right_loop && NUREX_FOLD_HAS(last->letters, row[2]))))
            members = add_cp_to_invlist(members, row[0]);
    }
    return members;
}

/* Share a fold across the boundary of an optional or unbounded repeat.
 * If the repeat is on the left, its ordinary exit and the shared fold
 * are tried at each place it can stop. A required first turn can also
 * be taken in the shared character. */
static void
S_nurex_fold_local_bridges(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LOCAL_BRIDGES;

    nurex_fold_list opened = { NULL, NULL };
    nurex_fold_term *after;
    nurex_fold_edge prev = { { 0 }, false };
    nurex_fold_edge end;
    for (nurex_fold_term *left = list->first; left; left = after, prev = end) {
        nurex_fold_term *right = after = left->next;
        nurex_fold_term *middle = NULL;
        end = nurex_fold_before(nurex_fold_edge_of(left, true), &prev);
        if (!right || left->bridge_considered) {
            nurex_fold_append(&opened, left);
            continue;
        }
        const bool left_optional = left->kind == NU_FOLD_REPEAT
            && left->min == 0 && left->max == 1;
        const bool left_loop = left->kind == NU_FOLD_REPEAT
            && left->min <= 1 && left->max == REG_INFTY;
        /* An optional letter that cannot share a fold can be absent, as
         * the x in [a-z]x?[a-z] is when this pair takes a sharp s. */
        if (left->kind == NU_FOLD_CLASS && right->kind == NU_FOLD_REPEAT
            && !right->min && right->max == 1 && right->next
            && right->next->kind == NU_FOLD_CLASS)
        {
            const nurex_fold_term *one = nurex_fold_only(&right->body);
            if (one && one->kind == NU_FOLD_RUN && one->length == 1
                && nurex_fold_end_letter(one->text[0]) == NUREX_FOLD_NO_LETTER)
            {
                middle = right;
                right = right->next;
            }
        }
        const bool right_optional = right->kind == NU_FOLD_REPEAT
            && !right->min && right->max == 1;
        const bool right_loop = right->kind == NU_FOLD_REPEAT
            && right->min <= 1 && right->max == REG_INFTY;
        const bool left_repeat = left_optional || left_loop;
        const bool right_repeat = right_optional || right_loop;
        const nurex_fold_term *a = left_repeat ? nurex_fold_only(&left->body) : left;
        const nurex_fold_term *b = right_repeat ? nurex_fold_only(&right->body) : right;
        const bool a_class = a && a->kind == NU_FOLD_CLASS && a->set->folded_letters;
        const bool b_class = b && b->kind == NU_FOLD_CLASS && b->set->folded_letters;
        const bool a_letter = a && a->kind == NU_FOLD_RUN && a->length == 1
                              && !a->written_class;
        const bool b_letter = b && b->kind == NU_FOLD_RUN && b->length == 1
                              && !b->written_class;
        if (!((a_class && (b_letter || (b_class && (left_repeat || right_repeat || middle))))
              || (a_letter && b_class))) {
            nurex_fold_append(&opened, left);
            continue;
        }
        /* Do not hide a different fold that could cross either side of
         * the pair, including when a quantifier can take nothing. */
        const nurex_fold_edge right_start = nurex_fold_edge_of(right, false);
        const nurex_fold_edge start = nurex_fold_before(nurex_fold_edge_of(left, false),
                                                      &right_start);
        const nurex_fold_edge last = nurex_fold_before(nurex_fold_edge_of(right, true), &end);
        const nurex_fold_edge next = nurex_fold_list_edge(right->next, false);
        if (nurex_fold_meet(&prev, &start) || nurex_fold_meet(&last, &next)) {
            nurex_fold_append(&opened, left);
            continue;
        }
        const nurex_fold_edge first_letters = nurex_fold_edge_of(a, true);
        const nurex_fold_edge last_letters = nurex_fold_edge_of(b, false);
        SV *gains = S_nurex_fold_bridge_members(aTHX_ &first_letters, &last_letters,
                                               left_loop, right_loop);
        if (!gains) {
            nurex_fold_append(&opened, left);
            continue;
        }

        after = right->next;
        end = last;
        nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
        SV *utf8_only = NULL;
        if (fold->depends) {
            invlist_intersection_(gains, PL_Latin1, &utf8_only);
            invlist_subtract_(gains, utf8_only, &gains);
            SAVEFREESV(utf8_only);
        }
        SAVEFREESV(gains);
        const nurex_fold_term *suffix = right_loop ? right : NULL;
        nurex_fold_term *bridge =
            S_nurex_fold_bridge_arm(aTHX_ fold, gains, utf8_only, suffix, b);
        nurex_fold_term *ordinary = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
        left->bridge_considered = true;
        right->bridge_considered = true;
        if (!left_loop)
            nurex_fold_append(&ordinary->body, left);
        if (middle) {
            middle->bridge_considered = true;
            nurex_fold_append(&ordinary->body, middle);
        }
        nurex_fold_append(&ordinary->body, right);
        const bool skip_first = left_repeat && left->lazy;
        nurex_fold_append(&choice->body, skip_first ? ordinary : bridge);
        nurex_fold_append(&choice->body, skip_first ? bridge : ordinary);
        if (!left_loop) {
            nurex_fold_append(&opened, choice);
        }
        else if (!left->min) {
            nurex_fold_append(&opened, left);
            nurex_fold_append(&opened, choice);
        }
        else {
            nurex_fold_term *all = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            nurex_fold_append(&all->body, left);
            nurex_fold_append(&all->body, choice);
            bridge = S_nurex_fold_bridge_arm(aTHX_ fold, gains, utf8_only, suffix, b);
            nurex_fold_term *enough = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
            nurex_fold_append(&enough->body, skip_first ? bridge : all);
            nurex_fold_append(&enough->body, skip_first ? all : bridge);
            nurex_fold_append(&opened, enough);
        }
        fold->changed = true;
    }
    *list = opened;
}

/* Expose the ends of literals beside scoped classes to the fixed-run
 * planner. Keep neighbouring letters together up to a place where no
 * fold can cross, so the part left as text has all its original folds.
 * The exposed letters are sets, independent of the pattern encoding. */
static void
S_nurex_fold_expose_class_run(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_EXPOSE_CLASS_RUN;

    nurex_fold_list exposed = { NULL, NULL };
    nurex_fold_term *after;
    const nurex_fold_term *prev = NULL;
    for (nurex_fold_term *term = list->first; term; prev = term, term = after) {
        after = term->next;
        if (term->kind != NU_FOLD_RUN || term->written_class || term->bridge_considered) {
            nurex_fold_append(&exposed, term);
            continue;
        }

        U32 prefix = 0, suffix = term->length;
        if (prev && prev->kind == NU_FOLD_CLASS && prev->set->folded_letters
            && !prev->bridge_considered)
        {
            const nurex_fold_edge a = nurex_fold_edge_of(prev, true);
            const nurex_fold_edge b = nurex_fold_edge_of(term, false);
            if (nurex_fold_meet(&a, &b))
                prefix = nurex_fold_needed(term, false);
        }
        if (after && after->kind == NU_FOLD_CLASS && after->set->folded_letters
            && !after->bridge_considered)
        {
            const nurex_fold_edge a = nurex_fold_edge_of(term, true);
            const nurex_fold_edge b = nurex_fold_edge_of(after, false);
            if (nurex_fold_meet(&a, &b))
                suffix = term->length - nurex_fold_needed(term, true);
        }
        if (!prefix && suffix == term->length) {
            nurex_fold_append(&exposed, term);
            continue;
        }

        /* Dependent non-ASCII literals keep their original byte
         * match, which need not be a single canonical letter. */
        bool known = true;
        for (U32 i = 0; i < term->length; i++) {
            if ((i < prefix || i >= suffix)
                && ((fold->depends && !isASCII(term->text[i]))
                    || term->text[i] == MICRO_SIGN))
            {
                known = false;
                break;
            }
        }
        if (!known) {
            nurex_fold_append(&exposed, term);
            continue;
        }

        for (U32 i = 0; i < term->length; ) {
            if (i >= prefix && i < suffix) {
                nurex_fold_term *text = nurex_fold_term(fold, NU_FOLD_RUN, term->node);
                text->text = term->text + i;
                text->length = suffix - i;
                nurex_fold_append(&exposed, text);
                i = suffix;
            }
            else {
                nurex_fold_term *unit = nurex_fold_letter_class(fold, term->text[i++]);
                resolved_regclass *set = (resolved_regclass *)unit->set;
                set->folded_letters = set->codepoints;
                unit->node = term->node;
                nurex_fold_append(&exposed, unit);
            }
        }
        fold->changed = true;
    }
    *list = exposed;
}

/* All rules that bring letters together, in their order. */
static void
S_nurex_fold_rewrite(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_REWRITE;

    if (fold->full)
        return;
    nurex_fold_join(fold, list);
    nurex_fold_absorb(fold, list);
    if (fold->tree->features.fold_classes && !fold->has_then)
        S_nurex_fold_local_bridges(aTHX_ fold, list);
    nurex_fold_open_all(fold, list);
    nurex_fold_open_classes(fold, list);
    nurex_fold_move(fold, list);
    if (fold->tree->features.fold_classes && !fold->has_then)
        S_nurex_fold_expose_class_run(aTHX_ fold, list);
}

/* The class of the characters whose fold is 'least' or more letters x, and
 * then a y unless that is NUREX_FOLD_NO_LETTER. 'single' is a class whose
 * members are added to those, or NULL. The result is NULL if there are no
 * such characters. Both letters are given by their number. */
static nurex_fold_term *
S_nurex_fold_spelled(pTHX_ nurex_fold *fold, const nurex_fold_term *single,
                     U32 x, U32 y, U32 least)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_SPELLED;

    SV *codepoints = single ? invlist_clone(single->set->codepoints, NULL)
                            : new_invlist_(4);
    SV *utf8_only = NULL;
    for (U32 i = 0; i < C_ARRAY_LENGTH(Multi_char_folds); i++) {
        const U32 * const letters = Multi_char_folds[i] + 1;
        U32 length = 0;
        while (length < UTF8_MAX_FOLD_CHAR_EXPAND && letters[length] == x)
            length++;
        if (length < least)
            continue;
        if (y != NUREX_FOLD_NO_LETTER) {
            if (length == UTF8_MAX_FOLD_CHAR_EXPAND || letters[length] != y)
                continue;
            length++;
        }
        if (length == UTF8_MAX_FOLD_CHAR_EXPAND
            || letters[length] == NUREX_FOLD_NO_LETTER)
            nurex_fold_add_multi(fold, i, &codepoints, &utf8_only);
    }
    if (!invlist_len_(codepoints) && !utf8_only) {
        SvREFCNT_dec_NN(codepoints);
        return NULL;
    }
    return nurex_fold_new_class(fold, codepoints, utf8_only);
}

/* Another class of the same characters. The program takes the lists of a
 * class apart as it is written, so no two nodes can have the same ones. */
static nurex_fold_term *
S_nurex_fold_same_class(pTHX_ nurex_fold *fold, const nurex_fold_term *term)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_SAME_CLASS;

    const resolved_regclass *set = term->set;
    return nurex_fold_new_class(fold, invlist_clone(set->codepoints, NULL),
                                set->utf8_only ? invlist_clone(set->utf8_only, NULL)
                                               : NULL);
}

/* Append a loop over one class with at least 'min' turns, and then another
 * class. */
static void
S_nurex_fold_append_loop(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                         const nurex_fold_term *some, const nurex_fold_term *last,
                         U32 min)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_APPEND_LOOP;

    nurex_fold_term *loop = nurex_fold_term(fold, NU_FOLD_REPEAT, NULL);
    loop->min = min;
    loop->max = REG_INFTY;
    nurex_fold_append(&loop->body, nurex_fold_same_class(fold, some));
    nurex_fold_append(list, loop);
    nurex_fold_append(list, nurex_fold_same_class(fold, last));
}

/* Append a choice with one alternative and return that. */
static nurex_fold_term *
S_nurex_fold_append_choice(pTHX_ nurex_fold *fold, nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_APPEND_CHOICE;

    nurex_fold_term *choice = nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
    nurex_fold_term *arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
    nurex_fold_append(&choice->body, arm);
    nurex_fold_append(list, choice);
    return arm;
}

/* In s+t one character can match the last s and the t, and the loop can
 * hold any number of letters before that. Which character is next always
 * decides what it is, so the letters can be read as characters. Let S be
 * those that are one or more s, T those that are a t, and J those that are
 * one or more s and then a t. A number says how many s they have.
 *
 *     s*t      S*[TJ]
 *     s+t      (?:S+[TJ]|J)
 *     s+st     (?:S1(?:S+[TJ]|J)|S2S*[TJ]|J2)     S2 and J2 are two or more
 *
 * From one place all of these match in one way at most, as s+t does, so
 * it does not matter whether the loop was lazy.
 *
 * T and J take the t as a whole character. If a character could have an s
 * together with what is before the loop, or the t with what is behind it,
 * the letters stay as they are. 'prev' and 'next' are what the terms on the
 * two sides can end and start with, 'next' as seen from the end of the run.
 *
 * Only a letter that can follow itself in a fold gets here. Any other loop
 * has given up an iteration to the letter behind it already.
 *
 * The result is false if this is no such loop. Otherwise the letters that
 * were used are taken off the run, and *prev is what is before the rest. */
static bool
S_nurex_fold_loop_then(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                       const nurex_fold_term *repeat, nurex_fold_term *run,
                       nurex_fold_edge *prev, const nurex_fold_edge *next)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_LOOP_THEN;

    UV letter;
    if (repeat->max != REG_INFTY || !nurex_fold_repeated(repeat, &letter))
        return false;
    U32 used = 0;
    while (used < run->length && run->text[used] == letter)
        used++;
    if (used == run->length || used > 2 || repeat->min > 2 - used)
        return false;
    const U32 min = repeat->min + used;
    const UV behind = run->text[used++];
    const U32 x = nurex_fold_letter(letter);
    const U32 y = nurex_fold_letter(behind);
    if (y == NUREX_FOLD_NO_LETTER || !NUREX_FOLD_HAS(Multi_char_fold_next[x], y))
        return false;

    nurex_fold_edge edge;
    Zero(&edge, 1, nurex_fold_edge);
    NUREX_FOLD_ADD(edge.letters, x);
    if (nurex_fold_meet(prev, &edge))
        return false;
    Zero(&edge, 1, nurex_fold_edge);
    NUREX_FOLD_ADD(edge.letters, y);
    if (used < run->length ? nurex_fold_pair(behind, run->text[used])
                           : nurex_fold_meet(&edge, next))
        return false;

    const nurex_fold_term *one = nurex_fold_letter_class(fold, letter);
    const nurex_fold_term *other = nurex_fold_letter_class(fold, behind);
    nurex_fold_term *both = nurex_fold_spelled(fold, NULL, x, y, 1);
    if (!one || !other || !both)
        return false;
    const nurex_fold_term *some =
        nurex_fold_spelled(fold, one, x, NUREX_FOLD_NO_LETTER, 2);
    const nurex_fold_term *last = nurex_fold_spelled(fold, other, x, y, 1);
    assert(some && last);

    run->text += used;
    run->length -= used;
    *prev = edge;
    fold->changed = true;
    if (!min) {
        nurex_fold_append_loop(fold, list, some, last, 0);
        return true;
    }

    nurex_fold_term *several = NULL;
    if (min == 2) {
        nurex_fold_term *arm = nurex_fold_append_choice(fold, list);
        nurex_fold_term *choice = list->last;
        nurex_fold_append(&arm->body, nurex_fold_same_class(fold, one));
        list = &arm->body;

        several = nurex_fold_spelled(fold, NULL, x, NUREX_FOLD_NO_LETTER, 2);
        if (several) {
            arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            nurex_fold_append(&arm->body, several);
            nurex_fold_append_loop(fold, &arm->body, some, last, 0);
            nurex_fold_append(&choice->body, arm);
        }
        several = nurex_fold_spelled(fold, NULL, x, y, 2);
        if (several) {
            arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
            nurex_fold_append(&arm->body, several);
            nurex_fold_append(&choice->body, arm);
        }
    }
    nurex_fold_term *arm = nurex_fold_append_choice(fold, list);
    nurex_fold_term *choice = list->last;
    nurex_fold_append_loop(fold, &arm->body, some, last, 1);
    arm = nurex_fold_term(fold, NU_FOLD_ARM, NULL);
    nurex_fold_append(&arm->body, both);
    nurex_fold_append(&choice->body, arm);
    return true;
}

/* Last, take care of the repeats of one letter or class that are left.
 * A loop gains the characters whose fold is several iterations of it. For
 * s{3,} the first three letters are written out, and the third of them
 * can be the first letter of such a character. 'prev' and 'next' are what
 * can be before and behind the list. */
static void
S_nurex_fold_close(pTHX_ nurex_fold *fold, nurex_fold_list *list,
                   const nurex_fold_edge *prev, const nurex_fold_edge *next)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_CLOSE;

    nurex_fold_edge none;
    Zero(&none, 1, nurex_fold_edge);
    nurex_fold_edge before = *prev;
    nurex_fold_list closed = { NULL, NULL };
    nurex_fold_term *after;
    for (nurex_fold_term *term = list->first; term; term = after) {
        after = term->next;
        if (term->kind == NU_FOLD_REPEAT && after && after->kind == NU_FOLD_RUN) {
            nurex_fold_edge behind = nurex_fold_list_edge(after->next, false);
            behind = nurex_fold_before(behind, next);
            if (nurex_fold_loop_then(fold, &closed, term, after, &before, &behind)) {
                if (!after->length)
                    after = after->next;
                continue;
            }
        }
        /* A class loses its letters when it gains characters. */
        const nurex_fold_edge last = nurex_fold_edge_of(term, true);
        if (term->kind == NU_FOLD_CHOICE) {
            nurex_fold_edge behind = nurex_fold_list_edge(after, false);
            behind = nurex_fold_before(behind, next);
            for (nurex_fold_term *arm = term->body.first; arm; arm = arm->next)
                nurex_fold_close(fold, &arm->body, &before, &behind);
        }
        else if (term->kind == NU_FOLD_CUT)
            nurex_fold_close(fold, &term->body, &none, &none);
        else if (term->kind == NU_FOLD_REPEAT) {
            nurex_fold_term *only = nurex_fold_only(&term->body);
            UV letter;
            if (!only || (only->kind != NU_FOLD_CLASS
                          && !(only->kind == NU_FOLD_RUN && only->length == 1)))
            {
                nurex_fold_edge outer = before;
                nurex_fold_edge behind = nurex_fold_list_edge(after, false);
                behind = nurex_fold_before(behind, next);
                if (term->max > 1) {
                    /* Another turn of it can be on either side. */
                    const nurex_fold_edge start =
                        nurex_fold_list_edge(term->body.first, false);
                    const nurex_fold_edge end =
                        nurex_fold_list_edge(term->body.first, true);
                    outer = nurex_fold_either(outer, &end);
                    behind = nurex_fold_either(behind, &start);
                }
                nurex_fold_close(fold, &term->body, &outer, &behind);
            }
            else if (term->max != REG_INFTY) {
                if (nurex_fold_repeated(term, &letter)
                    && term->max <= NUREX_FOLD_WRITE_OUT)
                {
                    nurex_fold_write_out(fold, &closed, term, only);
                    before = nurex_fold_before(last, &before);
                    continue;
                }
            }
            else if (only->kind == NU_FOLD_CLASS) {
                if (NUREX_FOLD_GAINS(only->letters, 1)) {
                    nurex_fold_term *gained = nurex_fold_gain(fold, only, 1, false);
                    if (!invlistEQ_(gained->set->codepoints,
                                    only->set->codepoints, false)
                        || (gained->set->utf8_only && !only->set->utf8_only)
                        || (gained->set->utf8_only
                            && !invlistEQ_(gained->set->utf8_only,
                                           only->set->utf8_only, false)))
                    {
                        if (!nurex_fold_gain_in_place(fold, term, gained))
                            fold->changed = true;
                        term->body.first = term->body.last = gained;
                    }
                }
            }
            else if (nurex_fold_repeated(term, &letter)
                     && term->min <= NUREX_FOLD_WRITE_OUT)
            {
                const nurex_fold_term *set = nurex_fold_letter_class(fold, letter);
                if (set && NUREX_FOLD_GAINS(set->letters, 1)) {
                    if (term->min > 1) {
                        nurex_fold_term *choice =
                            nurex_fold_term(fold, NU_FOLD_CHOICE, NULL);
                        for (U32 over = 0; over < UTF8_MAX_FOLD_CHAR_EXPAND; over++) {
                            if (over && !NUREX_FOLD_GAINS(set->letters, over))
                                break;
                            nurex_fold_term *arm =
                                nurex_fold_term(fold, NU_FOLD_ARM, NULL);
                            nurex_fold_append_text(fold, &arm->body, &letter, 1,
                                                   term->min - over);
                            if (over)
                                nurex_fold_append(&arm->body,
                                    nurex_fold_gain(fold, set, over, true));
                            nurex_fold_append(&choice->body, arm);
                        }
                        nurex_fold_append(&closed, choice);
                        term->min = 0;
                        fold->changed = true;
                    }
                    nurex_fold_term *gained = nurex_fold_gain(fold, set, 1, false);
                    if (!nurex_fold_gain_in_place(fold, term, gained))
                        fold->changed = true;
                    term->body.first = term->body.last = gained;
                }
            }
        }
        nurex_fold_append(&closed, term);
        before = nurex_fold_before(last, &before);
    }
    *list = closed;
}

/* A node for something the rules made. It takes its place in the source
 * from 'like'. S_nurex_join_folds() sets the captures in it. */
static nurex_node *
S_nurex_fold_new_node(pTHX_ struct nurex_tree *tree, U16 kind,
                      const nurex_node *like)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_NEW_NODE;

    nurex_node *node = nurex_alloc_node(tree);
    node->kind = kind;
    node->start = like->start;
    node->end = like->end;
#ifdef DEBUGGING
    node->origin = like->origin;
    /* The text of a class that gets a quantifier ends before that. */
    node->quant_start = like->quantified ? like->quant_start : like->end;
#endif
    node->clear_captures = like->clear_captures;
    node->repeat_min = node->repeat_max = 1;
    node->quantifier_mode = NU_GREEDY;
    return node;
}

/* Add a run to the literal pool and to the tree, in pieces that fit the
 * length of one literal. */
static void
S_nurex_fold_build_text(pTHX_ nurex_fold *fold, const nurex_fold_term *run,
                        nurex_node *parent)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BUILD_TEXT;

    struct nurex_tree *tree = fold->tree;
    const nurex_node *like = run->node ? run->node : parent;
    for (U32 i = 0; i < run->length; ) {
        U8 text[U8_MAX + UTF8_MAXBYTES];
        U32 bytes = 0;
        bool folds = false, problematic = false;
        while (i < run->length) {
            const UV cp = run->text[i];
            const U32 len = tree->utf8 ? UVCHR_SKIP(cp) : 1;
            if (bytes + len > U8_MAX)
                break;
            if (tree->utf8)
                uvchr_to_utf8(text + bytes, cp);
            else {
                assert(cp <= U8_MAX);
                text[bytes] = (U8)cp;
            }
            folds |= cp <= U8_MAX ? IS_IN_SOME_FOLD_L1(cp)
                                  : invlist_contains_cp_(PL_in_some_fold, cp);
            problematic |= cp == MICRO_SIGN;
            bytes += len;
            i++;
        }
        if (tree->used > U32_MAX - bytes) {
            /* diag_listed_as: Regexp out of space in regex m/%s/ */
            Perl_croak(aTHX_ "Regexp out of space");
        }
        if (tree->used + bytes > tree->literal_capacity) {
            const U32 capacity = tree->used > U32_MAX / 2 - U8_MAX
                               ? U32_MAX : 2 * (tree->used + U8_MAX);
            char *literals;
            Newx(literals, capacity, char);
            SAVEFREEPV(literals);
            Copy(tree->literals, literals, tree->used, char);
            tree->literals = literals;
            tree->literal_capacity = capacity;
        }
        nurex_node *node = nurex_fold_new_node(tree, NU_LITERAL, like);
        NUREX_OFFSET(node) = tree->used;
        NUREX_LITERAL(node).length = NUREX_LITERAL(node).match_length = bytes;
        Copy(text, tree->literals + tree->used, bytes, U8);
        tree->used += bytes;
        node->op = !folds ? EXACT_NF
                 : fold->depends ? EXACTF
                 : !tree->utf8 && (problematic
                                   || nurex_contains_ss((const char *)text, (U16)bytes))
                   ? EXACTFUP : EXACTFU;
        nurex_append_child(parent, node);
    }
}

/* Put the quantifier of a repeat on the node that is its body. */
static void
S_nurex_fold_quantify(nurex_node *node, const nurex_fold_term *repeat,
                      bool possessive)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_QUANTIFY;

    node->quantified = true;
    node->once = false;
    node->repeat_min = repeat->min;
    node->repeat_max = repeat->max;
    node->quantifier_mode = possessive ? NU_POSSESSIVE
                          : repeat->lazy ? NU_LAZY : NU_GREEDY;
    if (repeat->node) {
        node->postponed = repeat->node->postponed;
        node->not_a_test = repeat->node->not_a_test;
        node->repeats_verb = repeat->node->repeats_verb;
        node->clear_captures = repeat->node->clear_captures;
    }
}

/* Write a list of terms back as the children of a sequence. */
static void
S_nurex_fold_build(pTHX_ nurex_fold *fold, const nurex_fold_list *list,
                   nurex_node *parent)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_BUILD;

    struct nurex_tree *tree = fold->tree;
    for (nurex_fold_term *term = list->first; term; term = term->next) {
        const nurex_node *like = term->node ? term->node : parent;
        switch (term->kind) {
            case NU_FOLD_RUN:
                nurex_fold_build_text(fold, term, parent);
                break;
            case NU_FOLD_CLASS: {
                nurex_node *node = nurex_fold_new_node(tree, NU_SET, like);
                /* An unchanged class keeps its number and its spelling. */
                if (term->node && !term->new_set) {
                    node->literal_form = NU_LITERAL_CLASS;
                    node->fold_classes = term->node->fold_classes;
                    node->fold_charset = term->node->fold_charset;
                    NUREX_TEXT(node) = NUREX_TEXT(term->node);
                }
                else
                    nurex_fold_set_class(fold, node, term->set);
                nurex_append_child(parent, node);
                break;
            }
            case NU_FOLD_CHOICE: {
                nurex_node *choice = nurex_fold_new_node(tree,
                    term->node ? term->node->kind : NU_CHOICE, like);
                tree->features.alternatives = true;
                nurex_append_child(parent, choice);
                for (const nurex_fold_term *arm = term->body.first; arm; arm = arm->next) {
                    nurex_node *sequence = nurex_fold_new_node(tree, NU_SEQUENCE,
                                               arm->node ? arm->node : choice);
                    nurex_append_child(choice, sequence);
                    nurex_fold_build(fold, &arm->body, sequence);
                }
                break;
            }
            case NU_FOLD_REPEAT:
            case NU_FOLD_CUT: {
                const bool cut = term->kind == NU_FOLD_CUT;
                const nurex_fold_term *repeat = cut ? nurex_fold_only(&term->body) : term;
                if (cut && (!repeat || repeat->kind != NU_FOLD_REPEAT)) {
                    nurex_node *atomic = nurex_fold_new_node(tree, NU_ATOMIC, like);
                    nurex_node *sequence = nurex_fold_new_node(tree, NU_SEQUENCE, like);
                    nurex_append_child(parent, atomic);
                    nurex_append_child(atomic, sequence);
                    nurex_fold_build(fold, &term->body, sequence);
                    break;
                }

                /* A repeat of one letter, class or group has its
                 * quantifier on that. Anything else needs a group. */
                const nurex_fold_term *only = nurex_fold_only(&repeat->body);
                nurex_node *body;
                if (only && (only->kind == NU_FOLD_CLASS || only->kind == NU_FOLD_CHOICE
                             || (only->kind == NU_FOLD_NODE && !only->whole)
                             || (only->kind == NU_FOLD_RUN && only->length == 1)))
                {
                    nurex_fold_build(fold, &repeat->body, parent);
                    body = parent->last_child;
                }
                else {
                    body = nurex_fold_new_node(tree, NU_CHOICE, like);
                    nurex_node *sequence = nurex_fold_new_node(tree, NU_SEQUENCE, like);
                    nurex_append_child(parent, body);
                    nurex_append_child(body, sequence);
                    nurex_fold_build(fold, &repeat->body, sequence);
                    tree->features.group_repeat = true;
                }
                if (body->kind == NU_CHOICE || body->kind == NU_RESET)
                    tree->features.group_repeat = true;
                nurex_fold_quantify(body, repeat, cut);
                break;
            }
            case NU_FOLD_NODE:
                /* The term around it has the quantifier, or it is gone. */
                if (!term->whole && term->node->quantified) {
                    term->node->quantified = false;
                    term->node->repeat_min = term->node->repeat_max = 1;
                    term->node->quantifier_mode = NU_GREEDY;
                }
                nurex_append_child(parent, term->node);
                break;
            case NU_FOLD_ARM:
                NOT_REACHED;
        }
    }
}

/* Whether two scoped classes that can share a character are next to each
 * other in the terms but not in the tree. Reading a sequence takes plain
 * groups apart, also within a repeat or an alternative, and the tree has
 * to be written again for S_nurex_plan_fold_class_runs() to see that. */
static bool
S_nurex_fold_exposed(const nurex_fold_list *list)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_EXPOSED;

    for (const nurex_fold_term *left = list->first; left; left = left->next) {
        if (nurex_fold_exposed(&left->body))
            return true;
        const nurex_fold_term *right = left->next;
        if (!right || left->kind != NU_FOLD_CLASS || right->kind != NU_FOLD_CLASS
            || !left->set->folded_letters || !right->set->folded_letters
            || !left->node || !right->node || left->node->next == right->node)
            continue;
        const nurex_fold_edge last = nurex_fold_edge_of(left, true);
        const nurex_fold_edge first = nurex_fold_edge_of(right, false);
        if (nurex_fold_meet(&last, &first))
            return true;
    }
    return false;
}

/* Apply the rules to one sequence on its own. */
static void
S_nurex_fold_sequence(pTHX_ nurex_fold *fold, nurex_node *sequence)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_SEQUENCE;

    nurex_fold_list list = { NULL, NULL };
    fold->changed = false;
    nurex_fold_read(fold, sequence, &list);
    nurex_fold_tidy(fold, &list);
    nurex_fold_rewrite(fold, &list);
    nurex_fold_edge none;
    Zero(&none, 1, nurex_fold_edge);
    nurex_fold_close(fold, &list, &none, &none);
    if (!fold->changed && fold->tree->features.fold_classes)
        fold->changed = nurex_fold_exposed(&list);
    if (!fold->changed || fold->full)
        return;
    fold->rewritten = true;
    if (fold->ask)
        return;
    sequence->first_child = sequence->last_child = NULL;
    nurex_fold_build(fold, &list, sequence);
}

/* Apply them to each sequence directly below a node. */
static void
S_nurex_fold_inside(pTHX_ nurex_fold *fold, nurex_node *node)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_INSIDE;

    for (nurex_node *child = node->first_child; child; child = child->next) {
        if (child->kind == NU_SEQUENCE)
            nurex_fold_sequence(fold, child);
        else
            nurex_fold_inside(fold, child);
    }
}

/* Whether the pattern has letters that a rule can bring together.
 * 'depends' asks about those under /d, and *other says whether there are
 * letters of the other sort. */
static bool
S_nurex_fold_wanted(pTHX_ struct nurex_tree *tree, bool depends, bool *other)
{
    PERL_ARGS_ASSERT_NUREX_FOLD_WANTED;

    nurex_fold fold;
    Zero(&fold, 1, nurex_fold);
    fold.tree = tree;
    fold.depends = depends;
    PERL_UNUSED_RESULT(nurex_fold_scan(&fold, tree->root));
    *other = fold.other;
    return fold.found;
}

/* Bring letters together that one character can match. See the start of
 * this file. The result is whether nodes were replaced. With 'ask' it is
 * whether they would be, and only a class can change, not the nodes. */
static bool
S_nurex_join_folds(pTHX_ RExC_state_t *pRExC_state, bool ask)
{
    PERL_ARGS_ASSERT_NUREX_JOIN_FOLDS;

    struct nurex_tree *tree = pRExC_state->nurex;
    bool rewritten = false;
    /* A pattern in which /d and /u meet, as when one qr// is put into
     * another, needs a turn for each. Letters of the two do not join. */
    bool depends = false;
    for (unsigned turn = 0; turn < 2; turn++, depends = !depends) {
        bool other;
        if (!nurex_fold_wanted(tree, depends, &other)) {
            if (!other)
                break;
            continue;
        }
        nurex_fold fold;
        Zero(&fold, 1, nurex_fold);
        fold.tree = tree;
        fold.depends = depends;
        fold.letters_left = NUREX_FOLD_ROOM;
        fold.ask = ask;
        fold.has_then = cBOOL(RExC_seen & REG_CUTGROUP_SEEN);
        nurex_fold_inside(&fold, tree->root);
        rewritten |= fold.rewritten;
        if (depends)
            RExC_seen_d_op = true;
    }
    if (!rewritten || ask)
        return rewritten;
#ifdef DEBUGGING
    tree->respelled = true;
#endif
    nurex_renumber(tree);
    return true;
}
