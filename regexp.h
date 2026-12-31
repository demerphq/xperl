/*    regexp.h
 *
 *    Copyright (C) 1993, 1994, 1996, 1997, 1999, 2000, 2001, 2003,
 *    2005, 2006, 2007, 2008 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 * Definitions etc. for regexp(3) routines.
 *
 * Caveat:  this is V8 regexp(3) [actually, a reimplementation thereof],
 * not the System V one.
 */
typedef U32 TRIE_JUMP_TYPE;
#define TRIE_JUMP_TYPE_MAX U32_MAX

#if defined(PERL_CORE) || defined(PERL_EXT_RE_BUILD)
/* A name for \N{...} that matches the empty string.  Only patterns have it.
 * toke.c passes it to the regex compiler for any name that charnames gives an
 * empty string for. */
#  define REGEX_EMPTY_NAME "PERL_EMPTY_STRING"
#endif

#ifndef PLUGGABLE_RE_EXTENSION
/* we don't want to include this stuff if we are inside of
   an external regex engine based on the core one - like re 'debug'*/

#  include "utf8.h"

typedef SSize_t regnode_offset;

struct regnode_meta {
    U8 type;
    U8 arg_len;
    U8 arg_len_varies;
    U8 off_by_arg;
};

/* this ensures that on alignment sensitive platforms
 * this struct is aligned on 32 bit boundaries */
union regnode_head {
    struct {
        union {
            U8 flags;
            U8 str_len_u8;
            U8 first_byte;
        } u_8;
        U8  type;
        U16 next_off;
    } data;
    U32 data_u32;
};

struct regnode {
    union regnode_head head;
};

typedef struct regnode regnode;

struct reg_substr_data;

struct reg_data;

struct regexp_engine;
struct regexp;

struct reg_substr_datum {
    SSize_t min_offset; /* min pos (in chars) that substr must appear */
    SSize_t max_offset; /* max pos (in chars) that substr must appear */
    SV *substr;		/* non-utf8 variant */
    SV *utf8_substr;	/* utf8 variant */
    SSize_t end_shift;  /* how many fixed chars must end the string */
};
struct reg_substr_data {
    U8      check_ix;   /* index into data[] of check substr */
    struct reg_substr_datum data[3];	/* Actual array */
};

#  ifdef PERL_ANY_COW
#    define SV_SAVED_COPY   SV *saved_copy; /* If non-NULL, SV which is COW from original */
#  else
#    define SV_SAVED_COPY
#  endif

/* offsets within a string of a particular /(.)/ capture
 * if you change this by adding new non-temporary fields
 * then be sure to update Perl_rxres_save() in pp_ctl.c */
typedef struct regexp_paren_pair {
    SSize_t start;
    SSize_t end;

    /* 'start_tmp' records a new opening position before the matching end
     * has been found, so that the old start and end values are still
     * valid, e.g.
     *	  "abc" =~ /(.(?{print "[$1]"}))+/
     *outputs [][a][b]
     * This field is not part of the API.  */
    SSize_t start_tmp;
} regexp_paren_pair;

#  if defined(PERL_IN_REGCOMP_ANY) || defined(PERL_IN_UTF8_C)
#    define invlist_union_(a, b, output) invlist_union_maybe_complement_2nd_(a, b, FALSE, output)
#    define invlist_intersection_(a, b, output) invlist_intersection_maybe_complement_2nd_(a, b, FALSE, output)

/* Subtracting b from a leaves in a everything that was there that isn't in b,
 * that is the intersection of a with b's complement */
#    define invlist_subtract_(a, b, output) invlist_intersection_maybe_complement_2nd_(a, b, TRUE, output)
#  endif

/* record the position of a (?{...}) within a pattern */

struct reg_code_block {
    STRLEN start;
    STRLEN end;
    OP     *block;
    REGEXP *src_regex;
};

/* array of reg_code_block's plus header info */

struct reg_code_blocks {
    int refcnt; /* we may be pointed to from a regex and from the savestack */
    int  count; /* how many code block slots currently in use */
    int  size;  /* how many slots allocated in code_block[]  */
    struct reg_code_block *cb; /* array of reg_code_block's */
};


/*
=for apidoc AyT||regexp
The regexp/REGEXP struct, see L<perlreapi> for further documentation
on the individual fields. The struct is ordered so that the most
commonly used fields are placed at the start.

Any patch that adds items to this struct will need to include
changes to F<sv.c> (C<Perl_re_dup()>) and F<regcomp.c>
(C<pregfree()>). This involves freeing or cloning items in the
regexp's data array based on the data item's type.
=cut
*/

/* NOTE: There is a copy of this struct in the documentation in perlreapi.pod
 *       if you make ANY changes please make sure they are ALSO made there.
 */
typedef struct regexp {
    /*----------------------------------------------------------------------
     * Fields required for compatibility with SV types
     */
    XPV_HEAD_;

    /*----------------------------------------------------------------------
     * Operational fields
     */

    const struct regexp_engine* engine; /* what engine created this regexp? */
    REGEXP *mother_re; /* what re is this a lightweight copy of? */
    HV *paren_names;   /* Optional hash of paren names */

    /*----------------------------------------------------------------------
     * Information about the match that the perl core uses to manage things
     */

    /* see comment in regcomp_internal.h about branch reset to understand
       the distinction between physical and logical capture buffers */
    U32 nparens;                    /* physical number of capture buffers */
    U32 logical_nparens;            /* logical_number of capture buffers */
    I32 *logical_to_parno;          /* map logical parno to first physical */
    I32 *parno_to_logical;          /* map every physical parno to logical */
    I32 *parno_to_logical_next;     /* map every physical parno to the next
                                       physical with the same logical id */

    SSize_t maxlen;    /* maximum possible number of chars in string to match */
    SSize_t minlen;    /* minimum possible number of chars in string to match */
    SSize_t minlenret; /* minimum possible number of chars in $& */
    STRLEN gofs;       /* chars left of pos that we search from */
                       /* substring data about strings that must appear in
                        * the final match, used for optimisations */

    struct reg_substr_data *substrs;

    /* private engine specific data */

    void *pprivate;    /* Data private to the regex engine which
                        * created this object. */

    U32 extflags;      /* Flags used both externally and internally */
    U32 intflags;      /* Engine Specific Internal flags */

    /*----------------------------------------------------------------------
     * Data about the last/current match. These are modified during matching
     */

    U32 lastparen;           /* highest close paren matched ($+) */
    U32 lastcloseparen;      /* last close paren matched ($^N) */
    regexp_paren_pair *offs; /* Array of offsets for (@-) and (@+) */
    regexp_paren_pair *offs_spare; /* To minimise allocation churn when this
                                    * regex was the last successful match */
    SSize_t *offs_utf8;      /* Cached character offsets, start/end pairs */
    char **recurse_locinput; /* used to detect infinite recursion: the lowest
                              * and highest positions of the open calls to
                              * each group, XXX: move to internal */

    /*---------------------------------------------------------------------- */

    /* offset from wrapped to the start of precomp */
    PERL_BITFIELD32 pre_prefix:4;

    /* original flags used to compile the pattern, may differ from
     * extflags in various ways */
    /* MUST be at least as wide as RXf_PMf_FLAGCOPYMASK */
    PERL_BITFIELD32 compflags:RXf_PMf_SHIFT_NEXT_;

    /* Is offs_spare already in use? */
    PERL_BITFIELD32 offs_spare_used:1;
    PERL_BITFIELD32 offs_utf8_valid:1;
    PERL_BITFIELD32 subvalid_utf8:1;
    PERL_BITFIELD32 subvalid_match_utf8:1;

    /* The byte that must begin any string this pattern matches, plus
     * 0x100, or zero if none is known. pp_match() uses it to
     * reject a match without calling the engine. */
    PERL_BITFIELD32 anchored_byte:9;

    /* pp_regcomp() has already run the get-magic of the target. pp_match()
     * clears this when it reads the target. */
    PERL_BITFIELD32 target_fetched:1;

    /* A copy made by own_capture_pm(), rather than of a qr// object */
    PERL_BITFIELD32 scope_copy:1;

    /* An outer scope may still need the match state below, though this is
     * not the last match of the current one. See own_capture_pm(). */
    PERL_BITFIELD32 maybe_held:1;

    /* A code block is running, and this is the match it belongs to, or was
     * the last match before that one. Or the matcher has run other Perl code
     * in this statement: see hold_captures(). maybe_held is set too. */
    PERL_BITFIELD32 held_by_code:1;

    /* maybe_held is set, and pp_regcomp() put the current pattern of the
     * op in a stand-in for it */
    PERL_BITFIELD32 pattern_moved:1;

    /*---------------------------------------------------------------------- */

    char *subbeg;       /* capture buffer; borrowed results require subvalid */
    SV *subvalid;       /* shared validity token for borrowed captures */
    SV_SAVED_COPY       /* If non-NULL, SV which is COW from original */
    SSize_t sublen;     /* Length of string pointed by subbeg */
    SSize_t suboffset;  /* byte offset of subbeg from logical start of str */
    SSize_t subcoffset; /* suboffset equiv, but in chars (for @-/@+) */

    /*----------------------------------------------------------------------
     * More Operational fields
     */

    CV *qr_anoncv;      /* the anon sub wrapped round qr/(?{..})/ */

    /* Where to look for the saved PL_curpm if maybe_held is set: an index
     * into a context stack, and one into the savestack */
    I32 held_ix;
    I32 held_saveix;
} regexp;

/* Is this a copy of a qr// object that the program supplied? */
#define RXp_IS_QR_COPY(prog) ((prog)->mother_re && !(prog)->scope_copy)


#define RXp_PAREN_NAMES(rx) ((rx)->paren_names)

#define RXp_OFFS_START(rx,n) \
     RXp_OFFSp(rx)[(n)].start 

#define RXp_OFFS_END(rx,n) \
     RXp_OFFSp(rx)[(n)].end 

#define RXp_OFFS_VALID(rx,n) \
     (RXp_OFFSp(rx)[(n)].end != -1 && RXp_OFFSp(rx)[(n)].start != -1 )


#define RX_OFFS_START(rx_sv,n)  RXp_OFFS_START(ReANY(rx_sv),n)
#define RX_OFFS_END(rx_sv,n)    RXp_OFFS_END(ReANY(rx_sv),n)
#define RX_OFFS_VALID(rx_sv,n)  RXp_OFFS_VALID(ReANY(rx_sv),n)

/* A pattern with a branch reset keeps one more entry in offs for each
 * logical capture number, after the physical captures. The start field
 * of that entry holds the physical capture of that number which was
 * closed most recently, or 0. An engine that sets logical_to_parno must
 * allocate these entries too, as perlreapi says. */
#define RXp_LATEST_IX(rx,logical) ((rx)->nparens + (logical))
#define RXp_OFFS_COUNT(rx)                                                  \
    ((rx)->nparens + 1                                                      \
     + ((rx)->logical_to_parno ? (rx)->logical_nparens : 0))
#define RX_OFFS_COUNT(rx_sv)    RXp_OFFS_COUNT(ReANY(rx_sv))

/*

=for apidoc Am|U32|RX_OFFS_COUNT|const REGEXP * rx_sv
Returns the number of C<regexp_paren_pair> entries in the C<offs> array
of the pattern. That is one more than the number of capture buffers, and
in a pattern with a branch reset group, C<(?|...)>, more again. Use it to
size a copy of the array.

=for apidoc Amh||RXp_OFFS_COUNT|const regexp * rx
Same as RX_OFFS_COUNT() but operates on a C<struct regexp *> instead of
an C<SV *>.

=cut

*/

/*

=for apidoc mh||RX_OFFSp|const REGEXP * rx_sv
Returns the RX_OFFS structure as a pointer.  This should NOT be used
directly, and the structure it returns may change in future versions of
perl.  Use one of the other RX_OFFS_xxx macros instead, which should be
stable as Perl evolves. The 'p' suffix on the macro is meant to indicate
both that the macro is "private" to the internals, and that it returns
a pointer.

=for apidoc Amh||RX_OFFS_START|const REGEXP * rx_sv|U32 n
Returns the start offset of the C<n>'th capture buffer, when
C<n> is 0 it refers to the overall match as a whole. A value of
-1 is returned if the C<n>'th capture buffer did not match.
In a pattern with a branch reset group, C<(?|...)>, several buffers
share a capture number, so use L</reg_logical_capture> to find the
buffer that a number refers to.

=for apidoc Amh||RXp_OFFS_START|const regexp * rx|U32 n
Same as RX_OFFS_START() but operates on a C<struct regexp *> instead of
an C<SV *>.

=for apidoc Amh||RX_OFFS_END|const REGEXP * rx_sv|U32 n
Returns the end offset of the C<n>'th capture buffer, when C<n> is 0 it
refers to the overall match as a whole. A value of
-1 is returned if the C<n>'th capture buffer did not match.

=for apidoc Amh||RXp_OFFS_END|const regexp * rx|U32 n
Same as RX_OFFS_END() but operates on a C<struct regexp *> instead of
an C<SV *>.

=for apidoc Amh||RX_OFFS_VALID|const REGEXP * rx_sv|U32 n
Returns true if the C<n>'th offset buffer matched, false otherwise, when
C<n> is 0 it refers to the overall match as a whole which should always
return true.

=for apidoc Amh||RXp_OFFS_VALID|const regexp * rx|U32 n
Same as RX_OFFS_VLAID() but operates on a C<struct regexp *> instead of
an C<SV *>.

=cut

*/

/* used for high speed searches */
typedef struct re_scream_pos_data_s
{
    char **scream_olds;		/* match pos */
    SSize_t *scream_pos;	/* Internal iterator of scream. */
} re_scream_pos_data;

/* regexp_engine structure. This is the dispatch table for regexes.
 * Any regex engine implementation must be able to build one of these.
 */
typedef struct regexp_engine {
    REGEXP* (*comp) (pTHX_ SV * const pattern, U32 flags);
    I32     (*exec) (pTHX_ REGEXP * const rx, char* stringarg, char* strend,
                     char* strbeg, SSize_t minend, SV* sv,
                     void* data, U32 flags);
    char*   (*intuit) (pTHX_
                        REGEXP * const rx,
                        SV *sv,
                        const char * const strbeg,
                        char *strpos,
                        char *strend,
                        const U32 flags,
                       re_scream_pos_data *data);
    SV*     (*checkstr) (pTHX_ REGEXP * const rx);
    void    (*rxfree) (pTHX_ REGEXP * const rx);
    void    (*numbered_buff_FETCH) (pTHX_ REGEXP * const rx, const I32 paren,
                                    SV * const sv);
    void    (*numbered_buff_STORE) (pTHX_ REGEXP * const rx, const I32 paren,
                                   SV const * const value);
    I32     (*numbered_buff_LENGTH) (pTHX_ REGEXP * const rx, const SV * const sv,
                                    const I32 paren);
    SV*     (*named_buff) (pTHX_ REGEXP * const rx, SV * const key,
                           SV * const value, const U32 flags);
    SV*     (*named_buff_iter) (pTHX_ REGEXP * const rx, const SV * const lastkey,
                                const U32 flags);
    SV*     (*qr_package)(pTHX_ REGEXP * const rx);
#  ifdef USE_ITHREADS
    void*   (*dupe) (pTHX_ REGEXP * const rx, CLONE_PARAMS *param);
#  endif
    REGEXP* (*op_comp) (pTHX_ SV ** const patternp, int pat_count,
                    OP *expr, const struct regexp_engine* eng,
                    REGEXP *old_re,
                    bool *is_bare_re, U32 orig_rx_flags, U32 pm_flags);
    U32     flags;      /* REGEXP_ENGINEf_* */
} regexp_engine;

/* The engine compiles with the experimental tree compiler. Only the
 * engines supplied with perl set this. */
#  define REGEXP_ENGINEf_NUREX  0x00000001

/* The private data of a regexp of the engine is a regexp_internal, with a
 * program for perl's own matcher. Test this before reading the private data
 * of a regexp that can come from any engine. The engines supplied with perl
 * all set it, so a regexp can go from one of them to another. */
#  define REGEXP_ENGINEf_PERL_PROGRAM  0x00000002

/*
  These are passed to the numbered capture variable callbacks as the
  paren name. >= 1 is reserved for actual numbered captures, i.e. $1,
  $2 etc.
*/
#  define RX_BUFF_IDX_CARET_PREMATCH  -5 /* ${^PREMATCH}  */
#  define RX_BUFF_IDX_CARET_POSTMATCH -4 /* ${^POSTMATCH} */
#  define RX_BUFF_IDX_CARET_FULLMATCH -3 /* ${^MATCH}     */
#  define RX_BUFF_IDX_PREMATCH        -2 /* $` */
#  define RX_BUFF_IDX_POSTMATCH       -1 /* $' */
#  define RX_BUFF_IDX_FULLMATCH        0 /* $& */

/*
  Flags that are passed to the named_buff and named_buff_iter
  callbacks above. Those routines are called from universal.c via the
  Tie::Hash::NamedCapture interface for %+ and %- and the re::
  functions in the same file.
*/

/* The Tie::Hash::NamedCapture operation this is part of, if any */
#  define RXapif_FETCH     0x0001
#  define RXapif_STORE     0x0002
#  define RXapif_DELETE    0x0004
#  define RXapif_CLEAR     0x0008
#  define RXapif_EXISTS    0x0010
#  define RXapif_SCALAR    0x0020
#  define RXapif_FIRSTKEY  0x0040
#  define RXapif_NEXTKEY   0x0080

/* Whether %+ or %- is being operated on */
#  define RXapif_ONE       0x0100 /* %+ */
#  define RXapif_ALL       0x0200 /* %- */

/* Whether this is being called from a re:: function */
#  define RXapif_REGNAME         0x0400
#  define RXapif_REGNAMES        0x0800
#  define RXapif_REGNAMES_COUNT  0x1000

/*
=for apidoc Am|REGEXP *|SvRX|SV *sv

Convenience macro to get the REGEXP from a SV.  This is approximately
equivalent to the following snippet:

    SvGETMAGIC(sv);
    if (SvROK(sv))
        sv = MUTABLE_SV(SvRV(sv));
    if (SvTYPE(sv) == SVt_REGEXP)
        return (REGEXP*) sv;

A tied hash or array element holding a regexp is also accepted.  An
element passed directly is fetched by the get-magic call above.  For one
reached through a reference, C<SvRX> uses the value last fetched into
the element and does not call C<FETCH>.  For a tied element a new mortal
copy of the regexp is returned, so the result is always an
C<SVt_REGEXP>.  The copy is freed at the next C<FREETMPS>, so a caller
that keeps the result must C<SvREFCNT_inc> it, and a loop that calls
C<SvRX> on such elements should free its temporaries.

C<NULL> will be returned if a REGEXP* is not found.

=for apidoc Am|bool|SvRXOK|SV* sv

Returns a boolean indicating whether the SV (or the one it references)
is a REGEXP, or a tied element holding one, as C<SvRX> would accept.
It makes no copy.

If you want to do something with the REGEXP* later use SvRX instead
and check for NULL.

=cut
*/

#  define SvRX(sv)   (Perl_get_re_arg(aTHX_ sv))
#  define SvRXOK(sv) (Perl_get_re_arg_ok(aTHX_ sv))

#  if defined(PERL_CORE) || defined(PERL_EXT)
/* A REGEXP, or a tied hash or array element holding one.  A tied element
 * is a PVLV with an LvTYPE of 't' (array) or 'T' (hash), which carries
 * the regexp body of a value assigned to it or fetched into it.  Other
 * PVLVs can hold a regexp body too, such as a substr() lvalue a regexp was
 * assigned through, but those are treated as plain lvalues, as ref()
 * reports them. */
#    define isREGEXP_or_tiedelem(sv)                                   \
        (SvTYPE(sv) == SVt_REGEXP                                     \
         || (isREGEXP(sv) && isALPHA_FOLD_EQ(LvTYPE(sv), 't')))
#  endif


/* Flags stored in regexp->extflags
 * These are used by code external to the regexp engine
 *
 * Note that the flags whose names start with RXf_PMf_ are defined in
 * op_reg_common.h, being copied from the parallel flags of op_pmflags
 *
 * NOTE: if you modify any RXf flags you should run regen.pl or
 * regen/regcomp.pl so that regnodes.h is updated with the changes.
 *
 */

#  include "op_reg_common.h"

#  define RXf_PMf_STD_PMMOD	(RXf_PMf_MULTILINE|RXf_PMf_SINGLELINE|RXf_PMf_FOLD|RXf_PMf_FOLD_FULL|RXf_PMf_EXTENDED|RXf_PMf_EXTENDED_MORE|RXf_PMf_NOCAPTURE)

#  define CASE_STD_PMMOD_FLAGS_PARSE_SET(pmfl, i_count, x_count)              \
    case IGNORE_PAT_MOD:    if (i_count == 0) {                             \
                                *(pmfl) |= RXf_PMf_FOLD;                    \
                                *(pmfl) &= ~RXf_PMf_FOLD_FULL;              \
                            }                                               \
                            else {                                          \
                                *(pmfl) |= RXf_PMf_FOLD|RXf_PMf_FOLD_FULL;  \
                            }                                               \
                            (i_count)++; break;                             \
    case MULTILINE_PAT_MOD: *(pmfl) |= RXf_PMf_MULTILINE;  break;           \
    case SINGLE_PAT_MOD:    *(pmfl) |= RXf_PMf_SINGLELINE; break;           \
    case XTENDED_PAT_MOD:   if (x_count == 0) {                             \
                                *(pmfl) |= RXf_PMf_EXTENDED;                \
                                *(pmfl) &= ~RXf_PMf_EXTENDED_MORE;          \
                            }                                               \
                            else {                                          \
                                *(pmfl) |= RXf_PMf_EXTENDED                 \
                                          |RXf_PMf_EXTENDED_MORE;           \
                            }                                               \
                            (x_count)++; break;                             \
    case NOCAPTURE_PAT_MOD: *(pmfl) |= RXf_PMf_NOCAPTURE; break;

/* Note, includes charset ones, assumes 0 is the default for them */
#  define STD_PMMOD_FLAGS_CLEAR(pmfl)                        \
    *(pmfl) &= ~(RXf_PMf_FOLD|RXf_PMf_FOLD_FULL|RXf_PMf_MULTILINE|RXf_PMf_SINGLELINE|RXf_PMf_EXTENDED|RXf_PMf_EXTENDED_MORE|RXf_PMf_CHARSET|RXf_PMf_NOCAPTURE)

/* chars and strings used as regex pattern modifiers
 * Singular is a 'c'har, plural is a "string"
 *
 * NOTE, KEEPCOPY was originally 'k', but was changed to 'p' for preserve
 * for compatibility reasons with Regexp::Common which highjacked (?k:...)
 * for its own uses. So 'k' is out as well.
 */
#  define DEFAULT_PAT_MOD      '^'    /* Short for all the default modifiers */
#  define EXEC_PAT_MOD         'e'
#  define KEEPCOPY_PAT_MOD     'p'
#  define NOCAPTURE_PAT_MOD    'n'
#  define ONCE_PAT_MOD         'o'
#  define GLOBAL_PAT_MOD       'g'
#  define CONTINUE_PAT_MOD     'c'
#  define MULTILINE_PAT_MOD    'm'
#  define SINGLE_PAT_MOD       's'
#  define IGNORE_PAT_MOD       'i'
#  define XTENDED_PAT_MOD      'x'
#  define NONDESTRUCT_PAT_MOD  'r'
#  define LOCALE_PAT_MOD       'l'
#  define UNICODE_PAT_MOD      'u'
#  define DEPENDS_PAT_MOD      'd'
#  define ASCII_RESTRICT_PAT_MOD 'a'

#  define ONCE_PAT_MODS        "o"
#  define KEEPCOPY_PAT_MODS    "p"
#  define NOCAPTURE_PAT_MODS   "n"
#  define EXEC_PAT_MODS        "e"
#  define LOOP_PAT_MODS        "gc"
#  define NONDESTRUCT_PAT_MODS "r"
#  define LOCALE_PAT_MODS      "l"
#  define UNICODE_PAT_MODS     "u"
#  define DEPENDS_PAT_MODS     "d"
#  define ASCII_RESTRICT_PAT_MODS "a"
#  define ASCII_MORE_RESTRICT_PAT_MODS "aa"

/* This string is expected by regcomp.c to be ordered so that the first
 * character is the flag in bit RXf_PMf_STD_PMMOD_SHIFT of extflags; the next
 * character is bit +1, etc. */
#  define STD_PAT_MODS        "msiixxn"

#  define CHARSET_PAT_MODS    ASCII_RESTRICT_PAT_MODS DEPENDS_PAT_MODS LOCALE_PAT_MODS UNICODE_PAT_MODS

/* This string is expected by XS_re_regexp_pattern() in universal.c to be ordered
 * so that the first character is the flag in bit RXf_PMf_STD_PMMOD_SHIFT of
 * extflags; the next character is in bit +1, etc. */
#  define INT_PAT_MODS    STD_PAT_MODS    KEEPCOPY_PAT_MODS

#  define EXT_PAT_MODS    ONCE_PAT_MODS   KEEPCOPY_PAT_MODS  NOCAPTURE_PAT_MODS
#  define QR_PAT_MODS     STD_PAT_MODS    EXT_PAT_MODS	   CHARSET_PAT_MODS
#  define M_PAT_MODS      QR_PAT_MODS     LOOP_PAT_MODS
#  define S_PAT_MODS      M_PAT_MODS      EXEC_PAT_MODS      NONDESTRUCT_PAT_MODS

/*
 * NOTE: if you modify any RXf flags you should run regen.pl or
 * regen/regcomp.pl so that regnodes.h is updated with the changes.
 *
 */

/*
  Set in Perl_pmruntime for a split. Will be used by regex engines to
  check whether they should set RXf_SKIPWHITE
*/
#  define RXf_SPLIT   RXf_PMf_SPLIT

/* Currently the regex flags occupy a single 32-bit word.  Not all bits are
 * currently used.  The lower bits are shared with their corresponding PMf flag
 * bits, up to but not including RXf_PMf_SHIFT_NEXT_.  The unused bits
 * immediately follow; finally the used RXf-only (unshared) bits, so that the
 * highest bit in the word is used.  This gathers all the unused bits as a pool
 * in the middle, like so: 11111111111111110000001111111111
 * where the '1's represent used bits, and the '0's unused.  This design allows
 * us to allocate off one end of the pool if we need to add a shared bit, and
 * off the other end if we need a non-shared bit, without disturbing the other
 * bits.  This maximizes the likelihood of being able to change things without
 * breaking binary compatibility.
 *
 * To add shared bits, do so in op_reg_common.h.  This should change
 * RXf_PMf_SHIFT_NEXT_ so that things won't compile.  Then come to regexp.h and
 * op.h and adjust the constant adders in the definitions of RXf_BASE_SHIFT and
 * Pmf_BASE_SHIFT down by the number of shared bits you added.  That's it.
 * Things should be binary compatible.  But if either of these gets to having
 * to subtract rather than add, leave at 0 and instead adjust all the entries
 * that are in terms of it.  But if the first one of those is already
 * RXf_BASE_SHIFT+0, there are no bits left, and a redesign is in order.
 *
 * To remove unshared bits, just delete its entry.  If you're where breaking
 * binary compatibility is ok to do, you might want to adjust things to move
 * the newly opened space so that it gets absorbed into the common pool.
 *
 * To add unshared bits, first use up any gaps in the middle.  Otherwise,
 * allocate off the low end until you get to RXf_BASE_SHIFT+0.  If that isn't
 * enough, move RXf_BASE_SHIFT down (if possible) and add the new bit at the
 * other end instead; this preserves binary compatibility.
 *
 * For the regexp bits, PL_reg_extflags_name[] in regnodes.h has a comment
 * giving which bits are used/unused */

#  define RXf_BASE_SHIFT (RXf_PMf_SHIFT_NEXT_ + 0)

/* What we have seen */
#  define RXf_NO_INPLACE_SUBST  (1U<<(RXf_BASE_SHIFT+2))
#  define RXf_EVAL_SEEN   	(1U<<(RXf_BASE_SHIFT+3))

/* Special */
#  define RXf_UNBOUNDED_QUANTIFIER_SEEN   (1U<<(RXf_BASE_SHIFT+4))
#  define RXf_CHECK_ALL   	(1U<<(RXf_BASE_SHIFT+5))

/* UTF8 related */
#  define RXf_MATCH_UTF8  	(1U<<(RXf_BASE_SHIFT+6)) /* $1 etc are utf8 */

/* Intuit related */
#  define RXf_USE_INTUIT_NOML	(1U<<(RXf_BASE_SHIFT+7))
#  define RXf_USE_INTUIT_ML	(1U<<(RXf_BASE_SHIFT+8))
#  define RXf_INTUIT_TAIL 	(1U<<(RXf_BASE_SHIFT+9))
#  define RXf_USE_INTUIT        (RXf_USE_INTUIT_NOML|RXf_USE_INTUIT_ML)

/* Do we have some sort of anchor? */
#  define RXf_IS_ANCHORED       (1U<<(RXf_BASE_SHIFT+10))

/* Copy and tainted info */
#  define RXf_COPY_DONE   	(1U<<(RXf_BASE_SHIFT+11))

/* post-execution: $1 et al are tainted */
#  define RXf_TAINTED_SEEN	(1U<<(RXf_BASE_SHIFT+12))
/* this pattern was tainted during compilation */
#  define RXf_TAINTED		(1U<<(RXf_BASE_SHIFT+13))

/* Flags indicating special patterns */
#  define RXf_START_ONLY        (1U<<(RXf_BASE_SHIFT+14)) /* Pattern is /^/ */
#  define RXf_SKIPWHITE         (1U<<(RXf_BASE_SHIFT+15)) /* Pattern is for a */
                                                          /* split " " */
#  define RXf_WHITE		(1U<<(RXf_BASE_SHIFT+16)) /* Pattern is /\s+/ */
#  define RXf_NULL		(1U<<(RXf_BASE_SHIFT+17)) /* Pattern is // */

/* See comments at the beginning of these defines about adding bits.  The
 * highest bit position should be used, so that if RXf_BASE_SHIFT gets
 * increased, the #error below will be triggered so that you will be reminded
 * to adjust things at the other end to keep the bit positions unchanged */
#  if RXf_BASE_SHIFT+17 > 31
#     error Too many RXf_PMf bits used.  See comments at beginning of these for what to do
#  endif

/*
 * NOTE: if you modify any RXf flags you should run regen.pl or
 * regen/regcomp.pl so that regnodes.h is updated with the changes.
 *
 */

#  ifdef NO_TAINT_SUPPORT
#    define RX_ISTAINTED(rx_sv)           0
#    define RXp_ISTAINTED(prog)           0
#    define RX_TAINT_on(rx_sv)            NOOP
#    define RXp_MATCH_TAINTED(prog)       0
#    define RX_MATCH_TAINTED(rx_sv)       0
#    define RXp_MATCH_TAINTED_on(prog)    NOOP
#    define RX_MATCH_TAINTED_on(rx_sv)    NOOP
#    define RXp_MATCH_TAINTED_off(prog)   NOOP
#    define RX_MATCH_TAINTED_off(rx_sv)   NOOP
#  else
#    define RX_ISTAINTED(rx_sv)           (RX_EXTFLAGS(rx_sv) & RXf_TAINTED)
#    define RXp_ISTAINTED(prog)           (RXp_EXTFLAGS(prog) & RXf_TAINTED)
#    define RX_TAINT_on(rx_sv)            (RX_EXTFLAGS(rx_sv) |= RXf_TAINTED)
#    define RXp_MATCH_TAINTED(prog)       (RXp_EXTFLAGS(prog) & RXf_TAINTED_SEEN)
#    define RX_MATCH_TAINTED(rx_sv)       (RX_EXTFLAGS(rx_sv) & RXf_TAINTED_SEEN)
#    define RXp_MATCH_TAINTED_on(prog)    (RXp_EXTFLAGS(prog) |= RXf_TAINTED_SEEN)
#    define RX_MATCH_TAINTED_on(rx_sv)    (RX_EXTFLAGS(rx_sv) |= RXf_TAINTED_SEEN)
#    define RXp_MATCH_TAINTED_off(prog)   (RXp_EXTFLAGS(prog) &= ~RXf_TAINTED_SEEN)
#    define RX_MATCH_TAINTED_off(rx_sv)   (RX_EXTFLAGS(rx_sv) &= ~RXf_TAINTED_SEEN)
#  endif

#  define RXp_HAS_CUTGROUP(prog)          ((prog)->intflags & PREGf_CUTGROUP_SEEN)

#  define RX_MATCH_TAINTED_set(rx_sv, t)  ((t) \
                                        ? RX_MATCH_TAINTED_on(rx_sv) \
                                        : RX_MATCH_TAINTED_off(rx_sv))

#  define RXp_MATCH_COPIED(prog)          (RXp_EXTFLAGS(prog) & RXf_COPY_DONE)
#  define RX_MATCH_COPIED(rx_sv)          (RX_EXTFLAGS(rx_sv) & RXf_COPY_DONE)
#  define RXp_MATCH_COPIED_on(prog)       (RXp_EXTFLAGS(prog) |= RXf_COPY_DONE)
#  define RX_MATCH_COPIED_on(rx_sv)       (RX_EXTFLAGS(rx_sv) |= RXf_COPY_DONE)
#  define RXp_MATCH_COPIED_off(prog)      (RXp_EXTFLAGS(prog) &= ~RXf_COPY_DONE)
#  define RX_MATCH_COPIED_off(rx_sv)      (RX_EXTFLAGS(rx_sv) &= ~RXf_COPY_DONE)
#  define RX_MATCH_COPIED_set(rx_sv,t)    ((t) \
                                         ? RX_MATCH_COPIED_on(rx_sv) \
                                         : RX_MATCH_COPIED_off(rx_sv))

#  define RXp_EXTFLAGS(rx)                ((rx)->extflags)
#  define RXp_COMPFLAGS(rx)               ((rx)->compflags)

/* For source compatibility. We used to store these explicitly.  */
#  define RX_PRECOMP(rx_sv)              (RX_WRAPPED(rx_sv) \
                                            + ReANY(rx_sv)->pre_prefix)
#  define RX_PRECOMP_const(rx_sv)        (RX_WRAPPED_const(rx_sv) \
                                            + ReANY(rx_sv)->pre_prefix)
/* FIXME? Are we hardcoding too much here and constraining plugin extension
   writers? Specifically, the value 1 assumes that the wrapped version always
   has exactly one character at the end, a ')'. Will that always be true?  */
#  define RX_PRELEN(rx_sv)                (RX_WRAPLEN(rx_sv) \
                                            - ReANY(rx_sv)->pre_prefix - 1)

#  define RX_WRAPPED(rx_sv)               SvPVX(rx_sv)
#  define RX_WRAPPED_const(rx_sv)         SvPVX_const(rx_sv)
#  define RX_WRAPLEN(rx_sv)               SvCUR(rx_sv)
#  define RX_CHECK_SUBSTR(rx_sv)          (ReANY(rx_sv)->check_substr)
#  define RX_REFCNT(rx_sv)                SvREFCNT(rx_sv)
#  define RX_EXTFLAGS(rx_sv)              RXp_EXTFLAGS(ReANY(rx_sv))
#  define RX_COMPFLAGS(rx_sv)             RXp_COMPFLAGS(ReANY(rx_sv))
#  define RXp_ENGINE(prog)                ((prog)->engine)
#  define RX_ENGINE(rx_sv)                (RXp_ENGINE(ReANY(rx_sv)))
#  define RXp_SUBBEG(prog)                ((prog)->subbeg)
#  define RX_SUBBEG(rx_sv)                (RXp_SUBBEG(ReANY(rx_sv)))
#  define RXp_SUBOFFSET(prog)             ((prog)->suboffset)
#  define RX_SUBOFFSET(rx_sv)             (RXp_SUBOFFSET(ReANY(rx_sv)))
#  define RXp_SUBCOFFSET(prog)            ((prog)->subcoffset)
#  define RX_SUBCOFFSET(rx_sv)            (RXp_SUBCOFFSET(ReANY(rx_sv)))
#  define RXp_OFFSp(prog)                 ((prog)->offs)
#  define RX_OFFSp(rx_sv)                 (RXp_OFFSp(ReANY(rx_sv)))
#  define RXp_LOGICAL_NPARENS(prog)       ((prog)->logical_nparens)
#  define RX_LOGICAL_NPARENS(rx_sv)       (RXp_LOGICAL_NPARENS(ReANY(rx_sv)))
#  define RXp_LOGICAL_TO_PARNO(prog)      ((prog)->logical_to_parno)
#  define RX_LOGICAL_TO_PARNO(rx_sv)      (RXp_LOGICAL_TO_PARNO(ReANY(rx_sv)))
#  define RXp_PARNO_TO_LOGICAL(prog)      ((prog)->parno_to_logical)
#  define RX_PARNO_TO_LOGICAL(rx_sv)      (RXp_PARNO_TO_LOGICAL(ReANY(rx_sv)))
#  define RXp_PARNO_TO_LOGICAL_NEXT(prog) ((prog)->parno_to_logical_next)
#  define RX_PARNO_TO_LOGICAL_NEXT(rx_sv) (RXp_PARNO_TO_LOGICAL_NEXT(ReANY(rx_sv)))
#  define RXp_NPARENS(prog)               ((prog)->nparens)
#  define RX_NPARENS(rx_sv)               (RXp_NPARENS(ReANY(rx_sv)))
#  define RXp_SUBLEN(prog)                ((prog)->sublen)
#  define RX_SUBLEN(rx_sv)                (RXp_SUBLEN(ReANY(rx_sv)))
#  define RXp_MINLEN(prog)                ((prog)->minlen)
#  define RX_MINLEN(rx_sv)                (RXp_MINLEN(ReANY(rx_sv)))
#  define RXp_MINLENRET(prog)             ((prog)->minlenret)
#  define RX_MINLENRET(rx_sv)             (RXp_MINLENRET(ReANY(rx_sv)))
#  define RXp_GOFS(prog)                  ((prog)->gofs)
#  define RX_GOFS(rx_sv)                  (RXp_GOFS(ReANY(rx_sv)))
#  define RXp_LASTPAREN(prog)             ((prog)->lastparen)
#  define RX_LASTPAREN(rx_sv)             (RXp_LASTPAREN(ReANY(rx_sv)))
#  define RXp_LASTCLOSEPAREN(prog)        ((prog)->lastcloseparen)
#  define RX_LASTCLOSEPAREN(rx_sv)        (RXp_LASTCLOSEPAREN(ReANY(rx_sv)))
#  define RXp_SAVED_COPY(prog)            ((prog)->saved_copy)
#  define RX_SAVED_COPY(rx_sv)            (RXp_SAVED_COPY(ReANY(rx_sv)))
#  define RXp_SUBSTRS(prog)               ((prog)->substrs)
#  define RX_SUBSTRS(rx_sv)               (RXp_SUBSTRS(ReANY(rx_sv)))
#  define RXp_PPRIVATE(prog)              ((prog)->pprivate)
#  define RX_PPRIVATE(rx_sv)              (RXp_PPRIVATE(ReANY(rx_sv)))
#  define RXp_QR_ANONCV(prog)             ((prog)->qr_anoncv)
#  define RX_QR_ANONCV(rx_sv)             (RXp_QR_ANONCV(ReANY(rx_sv)))
#  define RXp_MOTHER_RE(prog)             ((prog)->mother_re)
#  define RX_MOTHER_RE(rx_sv)             (RXp_MOTHER_RE(ReANY(rx_sv)))
#  define RXp_PRE_PREFIX(prog)            ((prog)->pre_prefix)
#  define RX_PRE_PREFIX(rx_sv)            (RXp_PRE_PREFIX(ReANY(rx_sv)))

/* Legacy test for a match whose byte length equals gofs. Do not use
 * this to decide whether //g made progress. With \G, gofs counts
 * characters and can describe a different branch of the pattern. */
#  define RXp_ZERO_LEN(prog) \
        (RXp_OFFS_START(prog,0) + (SSize_t)RXp_GOFS(prog) \
          == RXp_OFFS_END(prog,0))
#  define RX_ZERO_LEN(rx_sv)              (RXp_ZERO_LEN(ReANY(rx_sv)))

#endif /* PLUGGABLE_RE_EXTENSION */

/* Stuff that needs to be included in the pluggable extension goes below here */

#include "regexp_constants.h"

#ifdef PERL_ANY_COW
#  define RXp_MATCH_COPY_FREE(prog)                                 \
    STMT_START {                                                    \
        if (RXp_SAVED_COPY(prog)) {                                 \
            SV_CHECK_THINKFIRST_COW_DROP(RXp_SAVED_COPY(prog));     \
        }                                                           \
        if (RXp_MATCH_COPIED(prog)) {                               \
            Safefree(RXp_SUBBEG(prog));                             \
            RXp_MATCH_COPIED_off(prog);                             \
        }                                                           \
        SvREFCNT_dec((prog)->subvalid);                              \
        (prog)->subvalid = NULL;                                     \
    } STMT_END
#else
#  define RXp_MATCH_COPY_FREE(prog)                     \
    STMT_START {                                        \
        if (RXp_MATCH_COPIED(prog)) {                   \
            Safefree(RXp_SUBBEG(prog));                 \
            RXp_MATCH_COPIED_off(prog);                 \
        }                                               \
        SvREFCNT_dec((prog)->subvalid);                  \
        (prog)->subvalid = NULL;                         \
    } STMT_END
#endif
#define RX_MATCH_COPY_FREE(rx_sv)       RXp_MATCH_COPY_FREE(ReANY(rx_sv))

#define RXp_MATCH_UTF8(prog)            (RXp_EXTFLAGS(prog) & RXf_MATCH_UTF8)
#define RX_MATCH_UTF8(rx_sv)            (RX_EXTFLAGS(rx_sv) & RXf_MATCH_UTF8)
#define RXp_MATCH_UTF8_on(prog)         (RXp_EXTFLAGS(prog) |= RXf_MATCH_UTF8)
#define RX_MATCH_UTF8_on(rx_sv)         (RXp_MATCH_UTF8_on(ReANY(rx_sv)))
#define RXp_MATCH_UTF8_off(prog)        (RXp_EXTFLAGS(prog) &= ~RXf_MATCH_UTF8)
#define RX_MATCH_UTF8_off(rx_sv)        (RXp_MATCH_UTF8_off(ReANY(rx_sv))
#define RXp_MATCH_UTF8_set(prog, t)     ((t) \
                                        ? RXp_MATCH_UTF8_on(prog) \
                                        : RXp_MATCH_UTF8_off(prog))
#define RX_MATCH_UTF8_set(rx_sv, t)     (RXp_MATCH_UTF8_set(ReANY(rx_sv), t))

/* Whether the pattern stored at RX_WRAPPED is in UTF-8  */
#define RX_UTF8(rx_sv)                  SvUTF8(rx_sv)


/* bits in flags arg of Perl_regexec_flags() */

#define REXEC_COPY_STR  0x01    /* Need to copy the string for captures. */
#define REXEC_CHECKED   0x02    /* re_intuit_start() already called. */
#define REXEC_SCREAM    0x04    /* currently unused. */
#define REXEC_IGNOREPOS 0x08    /* use stringarg, not pos(), for \G match */
#define REXEC_NOT_FIRST 0x10    /* This is another iteration of //g:
                                   no need to copy string again */

                                     /* under REXEC_COPY_STR, it's ok for the
                                        engine (modulo PL_sawamperand etc)
                                        to skip copying: ... */
#define REXEC_COPY_SKIP_PRE  0x20    /* ...the $` part of the string, or */
#define REXEC_COPY_SKIP_POST 0x40    /* ...the $' part of the string */
#define REXEC_FAIL_ON_UNDERFLOW 0x80 /* fail the match if $& would start before
                                        the start pos (so s/.\G// would fail
                                        on second iteration). An anchored
                                        \G that needs an earlier start fails
                                        at once, and an unanchored \G
                                        doesn't search before it. */
#define REXEC_BORROW_STR 0x100 /* track the ordinary scalar /g borrowed subject */
#define REXEC_UTF8_KNOWN 0x200 /* the string is UTF-8 if and only if
                                  REXEC_UTF8 is set; ignore SvUTF8(sv),
                                  which may have changed since the caller
                                  took the string. Under "use bytes" the
                                  string is still matched as bytes. */
#define REXEC_UTF8       0x400
#define REXEC_GLOBAL_MATCH 0x800 /* m//g: a match may begin before
                                    stringarg only through \G, and must
                                    then end after stringarg */
#define REXEC_KEEP_MARKS_ON_FAIL 0x1000 /* Another search in a bulk operation
                                           has already succeeded. */

#if defined(PERL_USE_GCC_BRACE_GROUPS)
#  define ReREFCNT_inc(re)						\
    ({									\
        /* This is here to generate a casting warning if incorrect.  */	\
        REGEXP *const rerefcnt_inc_ = (re);				\
        assert(SvTYPE(rerefcnt_inc_) == SVt_REGEXP);			\
        SvREFCNT_inc(rerefcnt_inc_);					\
        rerefcnt_inc_;							\
    })
#  define ReREFCNT_dec(re)						\
    ({									\
        /* This is here to generate a casting warning if incorrect.  */	\
        REGEXP *const rerefcnt_dec_ = (re);				\
        SvREFCNT_dec(rerefcnt_dec_);					\
    })
#else
#  define ReREFCNT_dec(re)	SvREFCNT_dec(re)
#  define ReREFCNT_inc(re)	((REGEXP *) SvREFCNT_inc(re))
#endif
#define ReANY(re)		Perl_ReANY((const REGEXP *)(re))

/* FIXME for plugins. */

#define FBMcf_TAIL_DOLLAR	1
#define FBMcf_TAIL_DOLLARM	2
#define FBMcf_TAIL_Z		4
#define FBMcf_TAIL_z		8
#define FBMcf_TAIL		(FBMcf_TAIL_DOLLAR|FBMcf_TAIL_DOLLARM|FBMcf_TAIL_Z|FBMcf_TAIL_z)

#define FBMrf_MULTILINE	1

struct regmatch_state;
struct regmatch_slab;

/* like regmatch_info_aux, but contains extra fields only needed if the
 * pattern contains (?{}). If used, is snuck into the second slot in the
 * regmatch_state stack at the start of execution */

typedef struct {
    REGEXP *rx;
    PMOP   *old_op;           /* saved value of PL_op and ... */
    REGEXP *old_op_val;       /* ... saved value of PM_GETRE(PL_op) if any */
    REGEXP *old_regcurpm_val; /* saved value of PM_GETRE(PL_reg_curpm) */
    PMOP    *curpm;     /* saved PL_curpm */
#ifdef PERL_ANY_COW
    SV      *saved_copy; /* saved saved_copy field from rex */
#endif
    char    *subbeg;    /* saved subbeg     field from rex */
    SV      *subvalid;  /* saved borrowed-capture validity record */
    STRLEN  sublen;     /* saved sublen     field from rex */
    STRLEN  suboffset;  /* saved suboffset  field from rex */
    STRLEN  subcoffset; /* saved subcoffset field from rex */
    SV      *sv;        /* $_  during (?{}) */
    MAGIC   *pos_magic; /* pos() magic attached to $_ */
    SSize_t pos;        /* the original value of pos() in pos_magic, or -1
                         * once the string in sv has changed */
    U16     pos_resets; /* MgPOS_RESETS() at the start of the match */
    bool    sv_utf8;    /* SvUTF8() of the string being matched */
    const char *strbeg; /* that string */
    const char *strend;
    SV   *final_replsv; /* the final value of $^R. */
    SV   *block_mark;   /* saved value while a block sees a name */
    SV   *block_mark_slot; /* $REGMARK in scope on entry to the block */
    SV   *eval_rx_owner; /* stands for this match in the magic that caches a
                            (??{}) pattern with code blocks */
    struct regmatch_db_block *db_block; /* the code block to show the
                            Perl debugger, or NULL without one */
    U8      pos_flags;  /* flags to be restored: MGf_BYTES and MGf_MINMATCH */
    U8   subbeg_flags;  /* flags describing the original subbeg state */
    U8   subvalid_utf8;
    U8   subvalid_match_utf8;
} regmatch_info_aux_eval;


/* Build a DEBUGGING perl with -DCHECK_CALL_CAPTURES=1 to compare the captures
 * where a subpattern call or a (??{ ... }) returns, is backtracked into or
 * fails, and whenever a failure pops a state. See struct call_check in
 * regexec.c. */
#ifndef CHECK_CALL_CAPTURES
#  define CHECK_CALL_CAPTURES 0
#endif

/* An entry in the capture trail. Each write to a capture during
 * S_regmatch() first records the previous value here, and backtracking
 * to a state rewinds the trail to the height it had when that state was
 * pushed. */

typedef struct regmatch_trail {
    struct regexp *rex;
    SSize_t start;
    SSize_t end;
    U32 paren;
    U16 lastparen;      /* regcomp limits a pattern to fewer than */
    U16 lastcloseparen; /* U16_MAX capture groups */
} regmatch_trail;

/* fields that logically  live in regmatch_info, but which need cleaning
 * up on croak(), and so are instead are snuck into the first slot in
 * the regmatch_state stack at the start of execution */

typedef struct {
    struct regexp_internal *rexi;
    regmatch_info_aux_eval *info_aux_eval;
    struct regmatch_state *old_regmatch_state; /* saved PL_regmatch_state */
    struct regmatch_slab  *old_regmatch_slab;  /* saved PL_regmatch_slab */
    struct slc_cache_item *slc; /* current super-liner cache array */
    struct regexp *offs_spare_prog; /* prog is using the offs_spare */
    /* saved PL_curpm_under when info_aux_eval is used; kept here since
     * info_aux_eval is the largest member of the regmatch_state union */
    PMOP *old_curpm_under;
    /* Names of backtracking verbs, which S_regmatch() borrows from the
     * patterns holding the verbs. They are kept here rather than in
     * S_regmatch() so that S_release_eval_rx() can reach them. */
    SV *sv_commit;   /* last mark name seen in failure */
    SV *sv_yes_mark; /* last mark name seen during a successful match */
    SV *popmark;     /* mark that (*SKIP:NAME) is looking for */
    SV *name_copy[3]; /* each of the above, once its pattern is freed */
    AV *eval_rx;     /* (??{}) patterns with verb arguments, innermost last */
    SV *last_commit; /* $REGERROR name from an earlier failed start
                        position, for verbs in a later one to replace */
    struct regmatch_trail *trail; /* heap capture trail, if it outgrew
                                   * the one on the C stack */
    U32 trail_size;               /* number of entries in trail */
#if CHECK_CALL_CAPTURES
    struct call_check *check;     /* records of what the captures were */
#endif
    /* If the pattern was the last to match, these go with the captures from
     * then, which are kept elsewhere during the match */
    U32 swap_lastparen;
    U32 swap_lastcloseparen;
    /* saved held_by_code of the pattern and of the last match before it,
     * when info_aux_eval is used */
    bool rx_held;
    bool curpm_held;
} regmatch_info_aux;


/*
=for apidoc Ay||regmatch_info
Some basic information about the current match that is created by
Perl_regexec_flags and then passed to regtry(), regmatch() etc.
It is allocated as a local var on the stack, so nothing should be
stored in it that needs preserving or clearing up on croak().
For that, see the aux_info and aux_info_eval members of the
regmatch_state union.

=cut
*/

typedef struct {
    REGEXP *prog;        /* the regex being executed */
    const char * strbeg; /* real start of string */
    char *strend;        /* one byte beyond last char of match string */
    char *till;          /* matches shorter than this fail (see minlen arg) */
    SV *sv;              /* the SV string currently being matched */
    char *ganch;         /* position of \G anchor */
    char *search_start;  /* under REXEC_GLOBAL_MATCH, where the caller
                            asked the search to start, else NULL; \G can
                            make an attempt start before it */
    char *cutpoint;      /* (*COMMIT) position (if any) */
    char *stclass_end;   /* find_byclass sets, used by re_stclass_match */
    regmatch_info_aux      *info_aux; /* extra fields that need cleanup */
    regmatch_info_aux_eval *info_aux_eval; /* extra saved state for (?{}) */
    U32 prior_match_utf8; /* RXp_MATCH_UTF8() before this match */
    bool intuit;         /* Top-level caller is either re_intuit_start()
                          * or re_stclass_match() */
    bool is_utf8_pat;    /* regex is utf8 */
    bool is_utf8_target; /* string being matched is utf8 */
    bool warned; /* we have issued a recursion warning; no need for more */
    bool tried;  /* regmatch() has run at least one attempt. */
    bool returned_verb; /* This search entered a returned pattern with a verb. */
    bool subject_changed; /* Code in this search, or anything in an earlier
                           * one, gave sv another value. */
    regexec_op_state *op_state; /* what the searches of an operation share.
                                 * NULL if this search is all of it. */

    /* Capture trail for S_regmatch(); see TRAIL_PUSH in regexec.c */
    struct regmatch_trail *trail;
    U32 trail_top;
    U32 trail_size;

    /* Some state cached between calls to (?{...}) to potentially
     * make further calls more efficient */
    CV *caller_cv;       /* who called us: a cached find_runcv(NULL) */
    CV *last_pushed_cv;  /* most recently called (?{...}) CV */
    PAD* last_pad;       /* pad used for last (?{...}) execution */
    /* vars holding private state between MULTICALLs */
    dMULTICALL;
} regmatch_info;

/* To be used where the matcher is about to run Perl code other than a code
 * block */
#define HOLD_MATCH_SUBJECT()                                            \
    STMT_START {                                                        \
        if (UNLIKELY(PL_regmatch_info != NULL))                         \
            hold_match_subject();                                       \
    } STMT_END

/* What the Perl debugger can be shown about the code block that a match
 * is running. There is one per match, made by reg_db_block_new() when
 * the match starts under the debugger. The matcher fills in the fields
 * for the block on every entry, which has to stay cheap, and
 * reg_db_block_view() reads them only if a debugger command asks. */
typedef struct regmatch_db_block {
    AV *frames;         /* @DB::_regex_frames as localized for this match */
    SV *self;           /* the scalar pushed there while a block runs */
    GV *step_gv;        /* $DB::_regex_step, which the rxs command sets */
    SV *view;           /* the description, once one has been asked for */
    const regmatch_info *reginfo;
    REGEXP *rx;         /* the pattern the block belongs to */
    const char *pos;    /* where in the subject the block was reached */
    regexp_paren_pair *offs; /* the capture offsets at that point */
    U32 offs_size;      /* how many pairs offs has room for */
    U32 lastparen;
    IV node;            /* offset of its regnode in the program */
    U32 depth;
    U8 kind;            /* 0 (?{ }), 1 (?(?{ })...), 2 (??{ }) */
    bool live;          /* a block is running; rx, pos and offs are valid */
    bool armed;         /* a step request was armed for this block */
} regmatch_db_block;


/* structures for holding and saving the state maintained by regmatch() */

/* How many (??{...}) patterns can be open that began at the same position */
#ifndef MAX_RECURSE_EVAL_NOCHANGE_DEPTH
#  define MAX_RECURSE_EVAL_NOCHANGE_DEPTH 1000
#endif

/* The +1 is because everything matches itself, which isn't included in
 * MAX_FOLD_FROMS; the +2 is based on the current Unicode standards needs, and
 * is unlikely to change.  An assertion should fail in regexec.c if it is too
 * low.  It is needed for certain edge cases involving multi-character folds
 * when the first component also participates in a fold individually. */
#define MAX_MATCHES (MAX_FOLD_FROMS + 1 + 2)

struct next_matchable_info {
    U8     first_byte_mask;
    U8     first_byte_anded;
    U32    mask32;
    U32    anded32;
    PERL_INT_FAST8_T count; /* Negative means not initialized */
    PERL_UINT_FAST8_T min_length;
    PERL_UINT_FAST8_T max_length;
    PERL_UINT_FAST8_T initial_definitive;
    PERL_UINT_FAST8_T initial_exact;
    PERL_UINT_FAST8_T lengths[MAX_MATCHES];

    /* The size is from trial and error, and could change with new Unicode
     * standards, in which case there is an assertion that should start
     * failing.  This size could be calculated in one of the regen scripts
     * dealing with Unicode, but khw thinks the likelihood of it changing is
     * low enough that it isn't worth the effort. */
    U8 matches[18];
};

typedef I32 CHECKPOINT;

typedef struct regmatch_state {
    int resume_state;		/* where to jump to on return */
    U16 path;                   /* the path's \G flag and fold offset
                                   before this choice */
    U32 trail_mark;		/* capture trail height when pushed */
    char *locinput;		/* where to backtrack in string on failure */
    char *loceol;
    struct regmatch_state *sr0; /* innermost script run open, or NULL */
#if CHECK_CALL_CAPTURES
    Size_t check_at;            /* record of the captures when pushed */
#endif

    union {

        /* the 'info_aux' and 'info_aux_eval' union members are cuckoos in
         * the nest. They aren't saved backtrack state; rather they
         * represent one or two extra chunks of data that need allocating
         * at the start of a match. These fields would logically live in
         * the regmatch_info struct, except that is allocated on the
         * C stack, and these fields are all things that require cleanup
         * after a croak(), when the stack is lost.
         * As a convenience, we just use the first 1 or 2 regmatch_state
         * slots to store this info, as we will be allocating a slab of
         * these anyway. Otherwise we'd have to malloc and then free them,
         * or allocate them on the save stack (where they will get
         * realloced if the save stack grows).
         * info_aux contains the extra fields that are always needed;
         * info_aux_eval contains extra fields that only needed if
         * the pattern contains code blocks
         * We split them into two separate structs to avoid increasing
         * the size of the union.
         */

        regmatch_info_aux info_aux;

        regmatch_info_aux_eval info_aux_eval;

        /* this is a fake union member that matches the first element
         * of each member that needs to store positive backtrack
         * information */
        struct {
            struct regmatch_state *prev_yes_state;
        } yes;


        /* NOTE: Regarding 'cp' and 'lastcp' in the following structs...
         *
         * In the majority of cases we use 'cp' for the "normal"
         * checkpoint for paren saves, and 'lastcp' for the addtional
         * paren saves that are done only under RE_PESSIMISTIC_PARENS.
         *
         * There may be a few cases where both are used always.
         * Regardless they tend be used something like this:
         *
         *   ST.cp = regcppush(rex, 0, maxopenparen);
         *   REGCP_SET(ST.lastcp);
         *
         * thus ST.cp holds the checkpoint from before we push parens,
         * and ST.lastcp holds the checkpoint from afterwards.
         */

        /* branchlike members */
        /* this is a fake union member that matches the first elements
         * of each member that needs to behave like a branch */
        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */

        } branchlike;

        struct {
            /* the first elements must match u.branchlike */
            struct regmatch_state *prev_yes_state;
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */

            regnode *next_branch;   /* next branch node */
            regnode *alt_start;     /* first node of this alternative */
            /* The node that ends this alternation, used to decide whether a
             * failing (*THEN) is inside the alternative being tried.  Only
             * set when the pattern has a (*THEN); NULL if not known. */
            regnode *alt_end;
            SV      *prev_yes_mark; /* $REGMARK name before the branch */
            SSize_t keep_start; /* start of match before the branch; only set
                                   when the pattern has a (*THEN) */
        } branch;

        struct {
            /* the first elements must match u.branchlike */
            struct regmatch_state *prev_yes_state;
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */

            U32         accepted;   /* how many accepting states left */
            bool        longfold;   /* saw a fold with a 1->n char mapping */
            U8          entry_off;  /* fold offset at the start of the words */
            TRIE_JUMP_TYPE   *jump;      /* positive offsets from me */
            regnode     *me;        /* Which node am I - needed for jump tries*/
            U8          *firstpos;  /* pos in string of first trie match */
            U32         firstchars; /* len in chars of firstpos from start */
            U32         nextword;   /* next word to try */
            U32         topword;    /* longest accepted word */
            SV          *prev_yes_mark; /* $REGMARK name before the trie */
            SSize_t     keep_start; /* start of match before the trie; only
                                       set when the pattern has a (*THEN) */
        } trie;

        /* special types - these members are used to store state for special
           regops like eval, if/then, lookaround and the markpoint state */
        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            struct regmatch_state *prev_curlyx;
            struct regmatch_state *prev_eval;
            REGEXP	*prev_rex;
            REGEXP      *returned_rx;   /* owned by the save stack */
            CHECKPOINT  cp;             /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;         /* see note above "struct branchlike" */
            U32         close_paren;    /* which close bracket is our end (+1) */
            U32         maxopenparen;   /* what it was at the call or, in the
                                           state of B, at its end */
            regnode     *B;             /* the node following us  */
            regnode     *call;          /* the GOSUB or EVAL node itself */
            SV          *prev_yes_mark; /* mark before entering A or B */
            /* the lowest and highest positions of the calls to the same
             * group that were open before this one, or NULL if none was.
             * For a (??{...}), those of any other (??{...}). */
            char        *prev_call_min;
            char        *prev_call_max;
            struct regmatch_state *prev_deferred; /* the innermost (??{...})
                                           that was open before this one */
            U32         same_pos;       /* (??{...}): how many that are open,
                                           with this one, began here */
            SSize_t     keep_start;     /* start of the match in the pattern
                                           of B before A returned */
            bool        ended_curlym;   /* (*ACCEPT) in A ended a CURLYM */
            bool        captures_saved; /* the captures from then are on the
                                           save stack at cp, to go back */
#ifdef DEBUGGING
            U8          expect;         /* See CHECK_CALL_TESTS */
            const char  *expect_at;
#endif
#if CHECK_CALL_CAPTURES
            Size_t      check_call;     /* record of the captures at the call
                                           or, in the state of B, at its end */
#endif
        } eval;

        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            I32     wanted;
            I32     logical;    /* saved copy of 'logical' var */
            CHECKPOINT lastcp;  /* capture state before the assertion/group */
            U32     body_trail_mark; /* trail height before the body */
            U16     count;      /* number of beginning positions, up to 256 */
            bool    prev_in_lookaround; /* what surrounds this one */
            char    *start;
            char    *end;
            regnode *me;        /* the IFMATCH/SUSPEND/UNLESSM node  */
            char    *prev_match_end;
            char    *prev_cutpoint; /* cutpoint before the assertion */
            SSize_t keep_start; /* start of match on entry, which a \K in
                                   the body can change */
            SV      *prev_yes_mark; /* $REGMARK name before the body ran */
        } ifmatch;              /* and SUSPEND/UNLESSM */

        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            struct regmatch_state *prev_mark;
            SV      *mark_name;
            char    *mark_loc;
            const regnode *cutgroup; /* CUTGROUP: the (*THEN) node */
            SV      *prev_yes_mark; /* $REGMARK name to restore on failure */
        } mark;

        struct {
            SSize_t offset;
        } keeper;

        /* quantifiers - these members are used for storing state for
           the regops used to implement quantifiers */
        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            struct regmatch_state *prev_curlyx; /* previous cur_curlyx */
            regnode     *me;        /* the CURLYX node  */
            regnode     *B;         /* the B node in /A*B/  */
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */
            bool	minmod;
            bool        saved_seen_nonregular; /* previous seen_nonregular */
            bool        clear_capture_mode;
            U8          lastoff;    /* fold offset that goes with lastloc */

            /* these two are modified by WHILEM */
            int         count;      /* how many instances of A we've matched */
            char        *lastloc;   /* where previous A matched (0-len detect) */
        } curlyx;

        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            struct regmatch_state *save_curlyx;
            U32         clear_mark;     /* trail height before a clear */
            CHECKPOINT  lastcp;         /* see note above "struct branchlike" */
            char        *save_lastloc;  /* previous curlyx.lastloc */
            U8	        *slc_byte;
            U8		slc_mask;
            bool        saved_seen_nonregular; /* previous seen_nonregular */
            U8          save_lastoff;   /* previous curlyx.lastoff */
        } whilem;

        struct {
            /* this first element must match u.yes */
            struct regmatch_state *prev_yes_state;
            U32         trail_base; /* trail entry for the capture */
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */
            I32         alen;       /* length of first-matched A string */
            I32         count;
            I32         gpos_count; /* the count at which an A first
                                       passed \G, or 0 */
            bool        gpos_before; /* the path had passed \G on entry */
            bool        minmod;
            regnode     *A, *B;     /* the nodes corresponding to /A*B/  */
            regnode     *me;        /* the curlym node */
            struct next_matchable_info Binfo;
            struct regmatch_state *ended_by; /* subpattern call whose (*ACCEPT)
                                                ended this; see u.eval */
        } curlym;

        struct {
            U32         paren;
            U32         trail_base; /* trail entry for the capture */
            bool        clear_capture_mode; /* CURLYN in clear capture mode */
            CHECKPOINT  cp;         /* see note above "struct branchlike" */
            CHECKPOINT  lastcp;     /* see note above "struct branchlike" */
            char        *maxpos;    /* highest possible point in string to match */
            SSize_t     count;
            SSize_t     min;        /* {m,n}; can be raised to count */
            int         max;
            regnode     *A, *B;     /* the nodes corresponding to /A*B/  */
            struct next_matchable_info Binfo;
        } curly; /* and CURLYN/PLUS/STAR */

        struct {
            CHECKPOINT  cp;
            CHECKPOINT  lastcp;
        } backref; /* REF and friends */
    } u;
} regmatch_state;



/* how many regmatch_state structs to allocate as a single slab.
 * We do it in 4K blocks for efficiency. The "4" is 3 for the prev,
 * next and first pointers, plus 1 for any mythical malloc overhead. The
 * U32s are the counters. */

#define PERL_REGMATCH_SLAB_SLOTS \
    ((4096 - 4 * sizeof (void*) - 4 * sizeof (U32)) / sizeof(regmatch_state))

typedef struct regmatch_slab {
    regmatch_state states[PERL_REGMATCH_SLAB_SLOTS];
    struct regmatch_slab *prev, *next;
    struct regmatch_slab *first;  /* the slab that starts this list */
    U32 index;      /* how many slabs come before this one */

    /* Used in the first slab only. S_trim_slabs() decides with them how
     * many slabs to keep for the next match. */
    U32 count;      /* slabs in the list */
    U32 deepest;    /* highest index used in the current run of matches */
    U32 matches;    /* how many matches of the current run have ended */
} regmatch_slab;


#define REG_FETCH_ABSOLUTE 1

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
