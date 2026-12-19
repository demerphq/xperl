/* Private tree and pass interfaces for the Nu-regex compiler. */
#ifndef PERL_REGCOMP_NUREX_H
#define PERL_REGCOMP_NUREX_H

/* Pass-local types used in the prototypes generated from embed.fnc. */
typedef struct nurex_arm nurex_arm;
typedef struct nurex_fragment nurex_fragment;
typedef struct nurex_layout nurex_layout;
typedef struct nurex_position nurex_position;
typedef struct nurex_repeat_rewrite nurex_repeat_rewrite;
typedef struct nurex_width_entry nurex_width_entry;
typedef struct nurex_word nurex_word;

/* A capture owns an ordered choice just like an ordinary group, with
 * its physical number in 'value'. */
enum nurex_kind {
    NU_CHOICE, NU_CAPTURE, NU_RESET, NU_SEQUENCE, NU_LITERAL, NU_CLASS, NU_SET,
    NU_BACKREF, NU_CONDITIONAL, NU_CALL, NU_ASSERTION, NU_ATOMIC, NU_ANCHOR,
    NU_BOUNDARY, NU_VERB, NU_POSIX, NU_LINEBREAK, NU_GRAPHEME, NU_CODEPOINT,
    NU_EVAL, NU_SCRIPT_RUN
};

enum nurex_literal_form {
    NU_LITERAL_BYTES, NU_LITERAL_POINT, NU_LITERAL_FOLD, NU_LITERAL_CLASS
};
enum nurex_numbering { NU_ABSOLUTE, NU_PREVIOUS, NU_FOLLOWING };
#ifdef DEBUGGING
typedef struct nurex_printer nurex_printer;
enum nurex_display { NU_PREVIEW, NU_DEPARSE, NU_PRETTY };
enum nurex_spelling { NU_INLINE_COMMENT = 1, NU_X_SPACE, NU_QUOTE };
#endif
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
    NU_SCRIPT_GROUP, NU_ATOMIC_SCRIPT_GROUP
};

/* One slot size lets the arena allocate any node from the same slab.
 * For now even a literal pays for the fields used by calls and assertions.
 * We could use kind to tag a union of the per-kind fields. Check their
 * lifetimes across passes first. A named call, for example, retains both
 * its name and its physical target after binding. */
typedef struct nurex_node {
    struct nurex_node *up;
    struct nurex_node *first_child, *last_child;
    struct nurex_node *prev, *next;
    SV *name;            /* Capture name or verb label */
    UV codepoint;
    U32 target;          /* Physical capture ID */
    U32 reference_end;   /* Diagnostic position before binding a reference */
    U32 repeat_min, repeat_max;
    U32 scoped_flags;    /* Class selection or dynamic eval */
    U32 parent, after;   /* Preorder cache, with after past the subtree */
#ifdef DEBUGGING
    bool layout_x, layout_end_x; /* Would /x ignore indentation here? */
    U32 quant_start;     /* Original byte offset of the quantifier */
#endif
    U32 origin;          /* Preorder ID assigned during parsing */
    U32 start, end;      /* Source bytes, end exclusive */
    U16 capture_floor, last_capture;
    U32 value;           /* Capture ID, reference number, literal offset or leaf kind */
    U32 length;          /* Literal bytes, or source bytes for a set */
    U16 match_length;    /* Literal bytes after joining */
    U16 kind;
    U16 op;              /* Literal, backreference or POSIX class regop */
    U8 numbering;
    U8 literal_form;
    U8 predicate;
    U8 assertion;
    U8 quantifier_mode;
    U8 eval_mode;
    bool quantified;
    bool auto_possessive; /* Emit atomically, keep greedy search properties */
    bool absolute_start;
    bool absorbed;       /* Literal joining removes this group. */
    bool postponed;
} nurex_node;

/* Node storage follows this header in the allocation. The union gives
 * the first node the same alignment as every subsequent node. */
union nurex_node_slab {
    union nurex_node_slab *next;
    nurex_node alignment;
};

/* Analysis uses the preorder index published after rewriting. */
typedef struct {
    U32 alternatives;    /* Ordered arm group, or zero for a single path */
    U16 repeat_op;       /* Planned fixed-width repeat, or zero */
    U8 lookbehind_min, lookbehind_max;
    bool empty_body;
} nurex_node_analysis;

typedef struct {
    SV *name;
    U32 node;
    U16 logical;
} nurex_capture;

typedef struct {
    SSize_t min, max;
} nurex_width;

typedef struct {
    nurex_width offset;
    SSize_t chars;
    STRLEN bytes;
    U32 id;
    SV *assembled;      /* Search text assembled from multiple leaves or iterations */
    U32 skip;           /* Bytes before the shared text in this literal */
    U32 choice;         /* Alternative plan index, or zero for a single path */
    bool tail;
} nurex_literal_check;

typedef struct {
    nurex_literal_check checks[2]; /* Fixed and floating offsets */
    U32 anchors;
    STRLEN gofs;
    bool check_all;
    U32 start_class;
    U32 prefix_end;      /* First node excluded from search checks */
    SV *initial_chars;
    U32 initial_posixl;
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
    bool group_repeat;
    bool references;
    bool alternatives;
    bool folds;
    bool joined;
} nurex_features;

struct nurex_tree {
    U32 count, current, used, set_count;
    U32 capacity, literal_capacity, capture_capacity, set_capacity;
    nurex_node *root;
    nurex_node **nodes;   /* Preorder index of the linked tree */
    union nurex_node_slab *node_slabs;
    nurex_node *slab_next, *slab_end;
    nurex_capture *captures;
    char *literals;
    resolved_regclass *classes;
    nurex_width width;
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
#ifdef DEBUGGING
    bool index_current;  /* All live subtrees have valid preorder intervals. */
    SV *cursor;
    U8 *spelling;        /* Ignored runs and literals needing quotes under /x */
    bool outer_xx;       /* Preserve class whitespace rules in PRETTY. */
    bool layout_x;       /* /x state if the pattern starts in extended mode */
    const char *source;
    U32 width_calls;
#endif
};

#endif
