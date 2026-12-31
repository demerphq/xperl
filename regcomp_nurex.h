/* Private tree and pass interfaces for the nurex compiler.
 *
 * A node has a stable address in a slab and a position in a preorder
 * array. Follow the links to edit the tree. Use the array to visit a
 * whole subtree [i, nodes[i]->after) or skip it in one step. During a
 * splice the array still holds the input positions. Rebuild
 * it before using those intervals to analyse the result.
 *
 * Capture identities must survive that rebuild. Binding resolves a
 * reference before rewriting. To get from a physical capture number
 * to its current position, look up captures[number].node.
 */
#ifndef PERL_REGCOMP_NUREX_H
#define PERL_REGCOMP_NUREX_H

/* Pass-local types used in the prototypes generated from embed.fnc. */
typedef struct nurex_arm nurex_arm;
typedef struct nurex_edge nurex_edge;
typedef struct nurex_first nurex_first;
typedef struct nurex_first_frame nurex_first_frame;
typedef struct nurex_first_plan nurex_first_plan;
typedef struct nurex_fragment nurex_fragment;
typedef struct nurex_initials nurex_initials;
typedef struct nurex_layout nurex_layout;

#if defined(PERL_IN_XSUB_RE) && defined(DEBUGGING)
/* Compiler-side records use the original node number through reindexing. */
enum {
    NU_REWRITE_JOIN = 1,
    NU_REWRITE_CLASS = 2,
    NU_REWRITE_REPEAT = 4,
    NU_REWRITE_POSSESSIVE = 8,
    NU_REWRITE_TRIE_PREFIX = 16,
    NU_REWRITE_TRIE = 32
};

struct nurex_debug_rewrite {
    U32 flags;
    U32 first, last; /* Byte range in the rendered pattern. */
    U32 pretty_first, pretty_last;
};
#endif
typedef struct nurex_position nurex_position;
typedef struct nurex_repeat_rewrite nurex_repeat_rewrite;
typedef struct nurex_stop nurex_stop;
typedef struct nurex_unit nurex_unit;
typedef struct nurex_width_entry nurex_width_entry;
typedef struct nurex_word nurex_word;
typedef struct nurex_row_part nurex_row_part;
typedef struct nurex_edge_words nurex_edge_words;
typedef struct nurex_fold nurex_fold;
typedef struct nurex_fold_atom nurex_fold_atom;
typedef struct nurex_fold_body nurex_fold_body;
typedef struct nurex_fold_edge nurex_fold_edge;
typedef struct nurex_fold_ends nurex_fold_ends;
typedef struct nurex_fold_list nurex_fold_list;
typedef struct nurex_fold_term nurex_fold_term;

/* A capture owns an ordered choice just like an ordinary group, with
 * its own physical number. */
enum nurex_kind {
    NU_CHOICE, NU_CAPTURE, NU_RESET, NU_SEQUENCE, NU_LITERAL, NU_CLASS, NU_SET,
    NU_BACKREF, NU_CONDITIONAL, NU_CALL, NU_ASSERTION, NU_ATOMIC, NU_ANCHOR,
    NU_BOUNDARY, NU_VERB, NU_POSIX, NU_LINEBREAK, NU_GRAPHEME, NU_CODEPOINT,
    NU_EVAL, NU_SCRIPT_RUN, NU_FOLD_CLASS_RUN, NU_WIDE_SEQUENCE
};

enum nurex_literal_form {
    NU_LITERAL_BYTES, NU_LITERAL_POINT, NU_LITERAL_FOLD, NU_LITERAL_CLASS,
    NU_LITERAL_BACKREF
};
enum nurex_numbering { NU_ABSOLUTE, NU_PREVIOUS, NU_FOLLOWING };
#ifdef DEBUGGING
typedef struct nurex_printer nurex_printer;
enum nurex_display { NU_PREVIEW, NU_DEPARSE, NU_PRETTY };
enum nurex_spelling {
    NU_INLINE_COMMENT = 1, NU_X_SPACE, NU_QUOTE, NU_QUOTE_XX,
    NU_LAYOUT_FLAGS, NU_BRACE,
    NU_REF_DIGITS, NU_OCTAL_DIGITS, NU_SHORT_HEX,
    NU_REMOVED           /* Source of a node a rewrite took out */
};
#endif
/* The type of a NU_BOUNDARY node for (*fold_break). No program has a boundary
 * of this type. The matcher for pending folds gets a TAIL that refuses them,
 * and otherwise S_nurex_drop_breaks() removes the node. The number is one that
 * the flags of a regnode, where a bound_type goes, cannot hold. */
enum { NU_FOLD_BREAK = U8_MAX + 1 };

enum nurex_quantifier_mode { NU_GREEDY, NU_LAZY, NU_POSSESSIVE };
enum nurex_verb {
    NU_ACCEPT, NU_FAIL, NU_MARK, NU_COMMIT, NU_PRUNE, NU_THEN, NU_SKIP
};
enum nurex_predicate { NU_TEST_CAPTURE, NU_TEST_ANY_RECURSION, NU_TEST_RECURSION,
                       NU_DEFINE, NU_TEST_ASSERTION, NU_TEST_EVAL };
enum nurex_eval_mode {
    NU_NO_EVAL, NU_NORMAL_EVAL, NU_DYNAMIC_EVAL, NU_OPTIMISTIC_EVAL
};
enum nurex_group_prefix {
    NU_NO_GROUP_PREFIX, NU_POSITIVE_LOOKAHEAD, NU_NEGATIVE_LOOKAHEAD,
    NU_POSITIVE_LOOKBEHIND, NU_NEGATIVE_LOOKBEHIND, NU_ATOMIC_GROUP,
    NU_SCRIPT_GROUP, NU_ATOMIC_SCRIPT_GROUP, NU_CLEAR_GROUP, NU_RETAIN_GROUP,
    NU_FOLD_CLASSES_GROUP
};

/* What the opening parenthesis told the parser. Used only while
 * reading the construct, never stored on an AST node. */
typedef struct {
    enum nurex_kind kind;
    enum nurex_group_prefix prefix;
    char *group_start;          /* Where to report an unmatched '(' */
    SV *name;                   /* Named capture, if any */
    I32 flags;                  /* Result for a complete atom */
} nurex_group_opening;

typedef struct {
    SV *one;
    SV *two;
    SV *three;
    U32 base;
} nurex_fold_class_step;

/* Read the member selected by the current kind. Class and literal
 * normalization share text, but replacing a backreference with a
 * literal overwrites ref. Keep no pointer into the old payload.
 * Neither a change of kind nor a rewrite transfers ownership of an SV.
 * The compiler save stack and mortal scope own those references. */
typedef union {
    struct {
        UV codepoint;
        U32 class_flags, set; /* Recheck the class after a UTF-8 upgrade */
        U32 offset;           /* Byte offset in the literal pool */
        /* Bytes before and after joining. Decoding makes at most 255
         * at a time. Joined text is limited by MAX_LONG_STR_LEN. */
        U32 length : 8, match_length : 24;
    } text;
    struct {
        SV *name;
        U32 target;          /* Physical capture ID after binding */
        U32 end;             /* Diagnostic position in the source */
        U32 number;          /* Logical number, or physical ID for a backward call */
        U8 numbering, predicate;
    } ref;
    struct {
        SV *label;
        U8 type;
    } verb;
    struct {
        U32 index, flags;
        U8 mode;
        bool optimistic;     /* No promise about how often it runs */
        bool fold_classes;   /* A returned string is in a (*fold_classes:...) */
    } eval;
    struct {
        nurex_fold_class_step *steps;
        U32 count, min;
    } fold_run;
    struct {
        SV *text;
        U8 flags;
    } wide_sequence;
    U32 capture;
    U32 posix;
    U32 boundary;
    struct {
        U16 least;           /* See Perl_nurex_measure_starts() */
        /* The same and the greatest length for a byte string, if either is
         * different there. Otherwise both are zero. */
        U16 byte_least, byte_most;
        U8 kind;
    } assertion;
    bool atomic_run;
    bool absolute_start;
} nurex_payload;

typedef struct nurex_node {
    struct nurex_node *up;
    struct nurex_node *first_child, *last_child;
    struct nurex_node *prev, *next;
    U32 parent, after;   /* Preorder cache, with after past the subtree */
    U32 start, end;      /* Source bytes, end exclusive */
#ifdef DEBUGGING
    U32 origin;          /* Preorder ID assigned during parsing */
    U32 quant_start;     /* Original byte offset of the quantifier */
#endif
    U32 repeat_min, repeat_max;
    U16 capture_floor, last_capture;
    U16 kind;
    U16 op;              /* Leaf regop, zero if none selected */
    U8 literal_form:4;   /* Class origin survives changes of kind */
    U8 fold_charset:3;
    U8 fold_classes:1;   /* Caseless classes here can share a subject character. */
    U8 quantifier_mode;
    bool quantified;
    bool clear_captures; /* Lexical mode, including a repeat on the group itself */
    bool auto_possessive:1; /* Commit to the greedy count on success */
    bool reserve_tail:1;  /* Commit only after reserving the next run's minimum */
    bool absorbed:1;     /* Literal joining removes this group. */
    bool postponed:1;    /* Can match a call or a (??{ ... }) */
    bool not_a_test:1;   /* Quantified, and iterations without text matter */
    bool repeats_verb:1; /* Quantified, with a verb that is not in a lookaround */
    bool cannot_match:1; /* Quantified, with a {n,m} in it whose n is above m */
    bool once:1;         /* Had a {1} that the rewrite removed */
    bool local_possessive:1; /* Commit only without an outside continuation */
    bool keeps_turns:1;  /* A group loop that never gives an iteration back */
    bool keeps_at_end:1; /* ... as long as nothing follows the pattern */
    bool written_class:1; /* A class that is not a letter, whatever its kind */
    bool never:1;        /* Cannot match. See S_nurex_drop_dead() */
    bool has_effect:1;   /* A lookaround with a call, with a property that
                          * is not defined yet, or with a block that returns
                          * a pattern, which can have a verb */
    bool simple_backref:1;
    bool full_fold:1; /* Parsed with full folding, including class lowering */
    bool pending_fold_bracket:1; /* Written brackets even if lowered to text */
    bool pending_fold_apart:1;   /* No fold can cross either edge, nor pass over it */
    bool pending_fold_own:1;     /* ... but between its own iterations */
    bool open_class:1;   /* The class is the alternation of its members */
    bool fold_third:1;   /* A class with a test that, in a lookbehind, can take
                          * a third of a character. */
    bool empty_test:1;   /* A (?[ ]) whose operators left no single characters
                          * of those written. The test for them still counts
                          * in the least length of a lookbehind. */
    bool fold_part:1;    /* A class that can match a part of a fold, since a
                          * member was written or it is in (*fold_classes:...).
                          * Others test a whole character, as \w does. */
    bool class_copy:1;   /* An arm of a class with the same fold as an earlier one */
    bool lost_copies:1;  /* A class that had such arms. It is not joined to text. */
    bool droppable:1;    /* Only here to keep the break of an empty lookaround.
                          * See S_nurex_settle_breaks(). */
#ifdef DEBUGGING
    bool print_arms:1;   /* Made from arms that are shorter to print */
#endif
    nurex_payload u;
} nurex_node;

/* Revisit the arena cost if the common LP64 layout grows. */
#if PTRSIZE == 8 && UVSIZE == 8
#  ifdef DEBUGGING
STATIC_ASSERT_DECL(sizeof(nurex_node) <= 112);
#  else
STATIC_ASSERT_DECL(sizeof(nurex_node) <= 104);
#  endif
#endif

/* Let the compiler supply any padding needed to align the nodes.
 * The allocation extends past first to hold the rest of the slab. */
struct nurex_node_slab {
    struct nurex_node_slab *next;
    nurex_node first;
};

/* Analysis uses the preorder index published after rewriting. */
typedef struct {
    U32 alternatives;    /* Ordered arm group, or zero for a single path */
    U16 repeat_op;       /* Planned fixed-width repeat, or zero */
    U8 lookbehind_min, lookbehind_max;
    bool empty_body;
    U8 repeat_flags;     /* Capture handling for CURLYN and CURLYM */
    bool partial_jump;   /* An arm in a partial trie that has jumps */
} nurex_node_analysis;

typedef struct {
    SV *name;
    U32 node;            /* Preorder index, refreshed after a splice batch */
    U16 logical;         /* Branch reset can give several groups this number */
} nurex_capture;

typedef struct {
    SSize_t min, max;
} nurex_width;

/* How the ways through a part of the pattern can lie around a \G, in
 * characters. The last three are NUREX_NO_WAY if there is no such way, and
 * OPTIMIZE_INFTY if there is no limit. See Perl_nurex_measure_gpos(). */
typedef struct {
    SSize_t least;       /* The least text that the part takes */
    SSize_t text;        /* The most text on a way that passes no \G */
    SSize_t start;       /* From the start to the first \G, at most */
    SSize_t end;         /* From the end to it, negative if text follows it */
    bool accepts;        /* An (*ACCEPT) in it can leave out what follows */
} nurex_reach;

typedef struct {
    nurex_width offset;
    SSize_t chars;
    STRLEN bytes;
    U32 id;
    SV *assembled;      /* Search text assembled from multiple leaves or iterations */
    U32 skip;           /* Bytes before the shared text in this literal */
    U32 choice;         /* Alternative plan index, or zero for a single path */
    SSize_t latest_min; /* Largest minimum prefix of any contributing arm */
    bool tail;
    bool referred;      /* Has text that a backreference repeats */
} nurex_literal_check;

/* The executor has two slots for text a match must contain. The fixed
 * one holds a word at a known offset from the start of the match, the
 * floating one a word that can be anywhere in a range of offsets.
 *
 * The planner also keeps a spare floating text. In (?:aaaa|(aa))+[^z]c the
 * loop has a floating "aa", which says nothing beside the fixed "aa" at the
 * start. The fixed text can be found or replaced after the floating one, so
 * only at the end is it known that the shorter "c" has to be used. */
enum nurex_check_slot {
    NU_CHECK_FIXED,
    NU_CHECK_FLOATING,
    NU_CHECK_SLOTS,
    NU_CHECK_SPARE = NU_CHECK_SLOTS,
    NU_CHECK_TEXTS
};

/* Which of two texts wins if they are equally long */
enum nurex_check_tie {
    NU_TIE_FIRST,       /* The one that is there */
    NU_TIE_TAIL,        /* One that ends at an end anchor */
    NU_TIE_EARLIER      /* The one with the least offset */
};

typedef struct {
    nurex_literal_check checks[NU_CHECK_TEXTS];
    nurex_literal_check plain[NU_CHECK_SLOTS]; /* The checks as they were before
                                                * one took such text */
    U32 anchors;
    STRLEN gofs;
    U32 byte_gofs;       /* As in struct regexp_internal */
    bool check_all;
    bool has_code;       /* Keep the established search rules around host code */
    U32 start_class;     /* Node index, or tree->count for none */
    U32 end_class;       /* Mandatory class immediately before EOS or SEOL */
    U32 tail_class;      /* Class run that ends a tail arm, or zero */
    U16 tail_back;       /* Most characters a tail arm takes before its run */
    U8 tail_flags;       /* REG_TAIL_ flags, zero for no tail floor */
    struct reg_tail_row *tail_row; /* Tail arms as a row of positions, or NULL */
    U32 *tail_row_nodes; /* The class node behind each position, zero for a literal */
    U32 skip_run;        /* Leading STAR whose failed run can be skipped, or zero */
    U32 prefix_end;      /* First node excluded from search checks */
    U32 behind_block;    /* Text from this node on has no greatest offset, so
                          * that it can only end the search */
    bool dies_at_start;  /* A call or a property that is not defined can die
                          * before the first character */
    SV *initial_chars;
    SV *trie_first_chars; /* First characters of a trie kept as the start class */
    struct reg_byte_set *boundary_first; /* Starts to try after a boundary */
    U32 initial_posixl;
    struct reg_call_tests *call_tests; /* Tests of the next character at a
                          * call, or NULL */
    U32 *call_slots;     /* The number of the test for each group, or zero */
} nurex_search_plan;

typedef struct {
    U32 first, after, count;
    STRLEN octets;
    bool words_only;
    bool all_prefixed;
    bool nested;
    bool has_empty;
} nurex_alternatives;

enum nurex_choice_method {
    NU_BRANCHES, NU_WORD_SET, NU_WORD_TRIE, NU_JUMP_TRIE, NU_SINGLE_WORD
};

typedef struct {
    nurex_alternatives group;
    enum nurex_choice_method method;
    U16 literal_type;
    U16 prefix_chars;
    U32 prefix_word;
    SV *set;
} nurex_choice_plan;

/* Record candidates while building the tree. Rewrites may remove them,
 * so a set flag only requests a pass. A clear flag rules it out. */
typedef struct {
    U32 quantifiers;
    U32 literals;        /* Normalized literal nodes before rewriting */
    U32 shorthands;      /* \w, [:alpha:] and the like outside a class */
    U32 dots;
    bool group_repeat;
    bool references;
    bool named_verbs;
    bool accepts;        /* An (*ACCEPT), wherever it is */
    bool calls;          /* A group can run from somewhere else */
    bool alternatives;
    bool assertions;     /* A lookaround of any kind */
    bool flag_changes;   /* A bare (?i), which lasts to the end of its group */
    bool end_tests;      /* \z, \Z or $ */
    bool folds;
    bool simple_folds;   /* A literal under simple folding, outside /l */
    bool empty_test;     /* Some node has empty_test. */
    bool explicit_folds; /* A scope with /ii or (*fold_classes:...). */
    bool fold_classes;   /* See S_nurex_fold_class_joins() */
    bool fold_class_counts; /* A repeat of such a class counts letters */
    bool fold_breaks;    /* (*fold_break) */
    bool droppable;      /* Some node is droppable. */
    bool class_copies;   /* See S_nurex_drop_class_copies() */
    bool late_sets;      /* A class as in S_nurex_is_late_set() */
    bool commits;        /* A possessive repeat or an atomic group */
    bool joined;
} nurex_features;

struct nurex_tree {
    /* During parsing current indexes the open node. used counts bytes
     * in the literal pool, independently of the source byte offsets. */
    U32 count, current, used, set_count;
    U32 capacity, literal_capacity, capture_capacity, set_capacity;
    nurex_node *root;
    nurex_node **nodes;   /* Preorder index of the linked tree */
    struct nurex_node_slab *node_slabs;
    nurex_node *slab_next, *slab_end;
    U8 small_slabs;      /* How many slabs of the small first size exist */
    nurex_capture *captures;
    char *literals;
    resolved_regclass *classes;
    nurex_width width;
    SSize_t gpos_distance; /* From the start of a match to the first \G */
    SSize_t gpos_byte_distance; /* The same in a byte string, never more */
    nurex_search_plan search;
    nurex_choice_plan *choices;
    nurex_node_analysis *analysis;
    nurex_features features;
    regnode_offset start_class_offset;
    bool promote_unicode;
    bool source_utf8;
    bool utf8;
    bool need_utf8;
    bool has_literal_points;
    bool split_caret; /* A lone ^ after interpolation, before rewriting. */
    bool pending_fold;
    bool pending_fold_bytes;
    bool pending_fold_aa;
    /* A code block that is not optimistic can count the ways through this
     * pattern. It is anywhere in the pattern, or in one that this pattern
     * was returned to. Known before parsing starts. */
    bool retries_counted;
    /* While widths are measured: the shortest text each called group
     * can match, indexed by node. NULL when calls are not tracked. */
    const SSize_t *call_min;
    /* While the starts of lookbehinds are worked out: each letter under /ii
     * counts for itself, and a group that is called can begin and end inside
     * a character. The warning about a lookbehind of variable length counts
     * whole characters. */
    bool lookbehind_starts;
    /* ... for a byte string, or the distance to a \G in one. The parts under
     * /d have the byte rules then, and no character has a longer fold under
     * those. */
    bool byte_starts;
    /* Each capture number names one group, so a plain backreference
     * repeats text that its group matched. */
    bool single_captures;
    /* A repeated capture may reach the same exit with different contents
     * without the rest of the pattern observing the retry. */
    bool can_retry_capture;
#ifdef DEBUGGING
    U32 source_sets;     /* Later sets need a synthesized spelling. */
    U32 parsed_sets;     /* Later sets up to those are letters in the source. */
    bool output_letters; /* S_nurex_output_letter() is true for some node. */
    bool index_current;  /* Check at pass boundaries, not during edits. */
    bool respelled;      /* Some nodes have no text in the source. */
    SV *cursor;
    SV *output;          /* Caller-owned destination for re::optimize */
    U8 *spelling;        /* Ignored runs and literals needing quotes under /x */
    bool outer_xx;       /* Preserve class whitespace rules in PRETTY. */
    const char *source;
#  ifdef PERL_IN_XSUB_RE
    void (*debug_ast)(pTHX_ const struct nurex_tree *, const char *);
    AV *source_parts;     /* Extra ranges by original node ID */
    AV *parse_rows;       /* Row text last reported while parsing */
    U32 parse_count;      /* Node count last reported while parsing */
    AV *ast_rows;         /* Rows of the last tree snapshot */
    struct nurex_debug_rewrite *debug_rewrites;
    U32 debug_rewrite_count;
    SV *rewrite_text;
    SV *pretty_text;
#  endif
    U32 width_calls;
#endif
};

#endif
