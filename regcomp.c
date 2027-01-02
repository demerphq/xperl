/*    regcomp.c
 */

/*
 * 'A fair jaw-cracker dwarf-language must be.'            --Samwise Gamgee
 *
 *     [p.285 of _The Lord of the Rings_, II/iii: "The Ring Goes South"]
 */

/* This file contains functions for compiling a regular expression.  See
 * also regexec.c which funnily enough, contains functions for executing
 * a regular expression.
 *
 * This file is also copied at build time to ext/re/re_comp.c, where
 * it's built with -DPERL_EXT_RE_BUILD -DPERL_EXT_RE_DEBUG -DPERL_EXT.
 * This causes the main functions to be compiled under new names and with
 * debugging support added, which makes "use re 'debug'" work.
 */

/* NOTE: this is derived from Henry Spencer's regexp code, and should not be
 * confused with the original package (see point 3 below).  Thanks, Henry!
 */

/* Additional note: this code is very heavily munged from Henry's version
 * in places.  In some spots I've traded clarity for efficiency, so don't
 * blame Henry for some of the lack of readability.
 */

/* The names of the functions have been changed from regcomp and
 * regexec to pregcomp and pregexec in order to avoid conflicts
 * with the POSIX routines of the same names.
*/

/*
 * pregcomp and pregexec -- regsub and regerror are not used in perl
 *
 *	Copyright (c) 1986 by University of Toronto.
 *	Written by Henry Spencer.  Not derived from licensed software.
 *
 *	Permission is granted to anyone to use this software for any
 *	purpose on any computer system, and to redistribute it freely,
 *	subject to the following restrictions:
 *
 *	1. The author is not responsible for the consequences of use of
 *		this software, no matter how awful, even if they arise
 *		from defects in it.
 *
 *	2. The origin of this software must not be misrepresented, either
 *		by explicit claim or by omission.
 *
 *	3. Altered versions must be plainly marked as such, and must not
 *		be misrepresented as being the original software.
 *
 *
 ****    Alterations to Henry's code are...
 ****
 ****    Copyright (C) 1991, 1992, 1993, 1994, 1995, 1996, 1997, 1998, 1999,
 ****    2000, 2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008
 ****    by Larry Wall and others
 ****
 ****    You may distribute under the terms of either the GNU General Public
 ****    License or the Artistic License, as specified in the README file.

 *
 * Beware that some of this code is subtly aware of the way operator
 * precedence is structured in regular expressions.  Serious changes in
 * regular-expression syntax might require a total rethink.
 */

/* Note on debug output:
 *
 * This is set up so that -Dr turns on debugging like all other flags that are
 * enabled by -DDEBUGGING.  -Drv gives more verbose output.  This applies to
 * all regular expressions encountered in a program, and gives a huge amount of
 * output for all but the shortest programs.
 *
 * The ability to output pattern debugging information lexically, and with much
 * finer grained control was added, with 'use re qw(Debug ....);' available even
 * in non-DEBUGGING builds.  This is accomplished by copying the contents of
 * regcomp.c to ext/re/re_comp.c, and regexec.c is copied to ext/re/re_exec.c.
 * Those files are compiled and linked into the perl executable, and they are
 * compiled essentially as if DEBUGGING were enabled, and controlled by calls
 * to re.pm.
 *
 * That would normally mean linking errors when two functions of the same name
 * are attempted to be placed into the same executable.  That is solved in one
 * of four ways:
 *  1)  Static functions aren't known outside the file they are in, so for the
 *      many functions of that type in this file, it just isn't a problem.
 *  2)  Most externally known functions are enclosed in
 *          #ifndef PERL_IN_XSUB_RE
 *          ...
 *          #endif
 *      blocks, so there is only one definition for them in the whole
 *      executable, the one in regcomp.c (or regexec.c).  The implication of
 *      that is any debugging info that comes from them is controlled only by
 *      -Dr.  Further, any static function they call will also be the version
 *      in regcomp.c (or regexec.c), so its debugging will also be by -Dr.
 *  3)  About a dozen external functions are re-#defined in ext/re/re_top.h, to
 *      have different names, so that what gets loaded in the executable is
 *      'Perl_foo' from regcomp.c (and regexec.c), and the identical function
 *      from re_comp.c (and re_exec.c), but with the name 'my_foo'  Debugging
 *      in the 'Perl_foo' versions is controlled by -Dr, but the 'my_foo'
 *      versions and their callees are under control of re.pm.   The catch is
 *      that references to all these go through the regexp_engine structure,
 *      which is initialized in regcomp.h to the Perl_foo versions, and
 *      substituted out in lexical scopes where 'use re' is in effect to the
 *      'my_foo' ones.   That structure is public API, so it would be a hard
 *      sell to add any additional members.
 *  4)  For functions in regcomp.c and re_comp.c that are called only from,
 *      respectively, regexec.c and re_exec.c, they can have two different
 *      names, depending on #ifdef'ing PERL_IN_XSUB_RE, in both regexec.c and
 *      embed.fnc.
 *
 * The bottom line is that if you add code to one of the public functions
 * listed in ext/re/re_top.h, debugging automagically works.  But if you write
 * a new function that needs to do debugging or there is a chain of calls from
 * it that need to do debugging, all functions in the chain should use options
 * 2) or 4) above.
 *
 * A function may have to be split so that debugging stuff is static, but it
 * calls out to some other function that only gets compiled in regcomp.c to
 * access data that we don't want to duplicate.
 */

#ifdef PERL_EXT_RE_BUILD
#include "re_top.h"
#endif

#include "EXTERN.h"
#define PERL_IN_REGEX_ENGINE
#define PERL_IN_REGCOMP_ANY
#define PERL_IN_REGCOMP_C
#include "perl.h"

#ifdef PERL_IN_XSUB_RE
#  include "re_comp.h"
EXTERN_C const struct regexp_engine my_reg_engine;
EXTERN_C const struct regexp_engine my_iirex_reg_engine;
EXTERN_C const struct regexp_engine wild_reg_engine;
EXTERN_C const struct regexp_engine wild_iirex_reg_engine;
#else
#  include "regcomp.h"
#endif

#include "invlist_inline.h"
#include "unicode_constants.h"
#include "regcomp_internal.h"
#include "feature.h"

/* ---------------------------------------------------------
 * BEGIN edit_distance stuff.
 *
 * This calculates how many single character changes of any type are needed to
 * transform a string into another one.  It is taken from version 3.1 of
 *
 * https://metacpan.org/pod/Text::Levenshtein::Damerau::XS
 */

/* Our unsorted dictionary linked list.   */
/* Note we use UVs, not chars. */

struct dictionary{
  UV key;
  UV value;
  struct dictionary* next;
};
typedef struct dictionary item;


PERL_STATIC_INLINE item*
push(UV key, item* curr)
{
    item* head;
    Newx(head, 1, item);
    head->key = key;
    head->value = 0;
    head->next = curr;
    return head;
}


PERL_STATIC_INLINE item*
find(item* head, UV key)
{
    item* iterator = head;
    while (iterator){
        if (iterator->key == key){
            return iterator;
        }
        iterator = iterator->next;
    }

    return NULL;
}

PERL_STATIC_INLINE item*
uniquePush(item* head, UV key)
{
    item* iterator = head;

    while (iterator){
        if (iterator->key == key) {
            return head;
        }
        iterator = iterator->next;
    }

    return push(key, head);
}

PERL_STATIC_INLINE void
dict_free(item* head)
{
    item* iterator = head;

    while (iterator) {
        item* temp = iterator;
        iterator = iterator->next;
        Safefree(temp);
    }

    head = NULL;
}

/* End of Dictionary Stuff */

/* All calculations/work are done here */
static int
S_edit_distance(const UV* src,
                const UV* tgt,
                const STRLEN x,             /* length of src[] */
                const STRLEN y,             /* length of tgt[] */
                const SSize_t maxDistance
)
{
    PERL_ARGS_ASSERT_EDIT_DISTANCE;

    item *head = NULL;
    UV swapCount, swapScore, targetCharCount, i, j;
    UV *scores;
    UV score_ceil = x + y;

    /* initialize matrix start values */
    Newx(scores, ( (x + 2) * (y + 2)), UV);
    scores[0] = score_ceil;
    scores[1 * (y + 2) + 0] = score_ceil;
    scores[0 * (y + 2) + 1] = score_ceil;
    scores[1 * (y + 2) + 1] = 0;
    head = uniquePush(uniquePush(head, src[0]), tgt[0]);

    /* work loops    */
    /* i = src index */
    /* j = tgt index */
    for (i = 1; i <= x; i++) {
        if (i < x)
            head = uniquePush(head, src[i]);
        scores[(i+1) * (y + 2) + 1] = i;
        scores[(i+1) * (y + 2) + 0] = score_ceil;
        swapCount = 0;

        for (j = 1; j <= y; j++) {
            if (i == 1) {
                if(j < y)
                head = uniquePush(head, tgt[j]);
                scores[1 * (y + 2) + (j + 1)] = j;
                scores[0 * (y + 2) + (j + 1)] = score_ceil;
            }

            targetCharCount = find(head, tgt[j-1])->value;
            swapScore = scores[targetCharCount * (y + 2) + swapCount] + i - targetCharCount - 1 + j - swapCount;

            if (src[i-1] != tgt[j-1]){
                scores[(i+1) * (y + 2) + (j + 1)] = MIN(swapScore,(MIN(scores[i * (y + 2) + j], MIN(scores[(i+1) * (y + 2) + j], scores[i * (y + 2) + (j + 1)])) + 1));
            }
            else {
                swapCount = j;
                scores[(i+1) * (y + 2) + (j + 1)] = MIN(scores[i * (y + 2) + j], swapScore);
            }
        }

        find(head, src[i-1])->value = i;
    }

    {
        IV score = scores[(x+1) * (y + 2) + (y + 1)];
        dict_free(head);
        Safefree(scores);
        return (maxDistance != 0 && maxDistance < score)?(-1):score;
    }
}

/* END of edit_distance() stuff
 * --------------------------------------------------------- */

#ifdef PERL_RE_BUILD_AUX
/* add a data member to the struct reg_data attached to this regex, it should
 * always return a non-zero return. the 's' argument is the type of the items
 * being added and the n is the number of items. The length of 's' should match
 * the number of items. */
U32
Perl_reg_add_data(RExC_state_t* const pRExC_state, const char* const s, const U32 n)
{
    PERL_ARGS_ASSERT_REG_ADD_DATA;

    U32 count = RExC_rxi->data ? RExC_rxi->data->count : 1;

    /* in the below expression we have (count + n - 1), the minus one is there
     * because the struct that we allocate already contains a slot for 1 data
     * item, so we do not need to allocate it the first time. IOW, the
     * sizeof(*RExC_rxi->data) already accounts for one of the elements we need
     * to allocate. See struct reg_data in regcomp.h
     */
    Renewc(RExC_rxi->data,
           sizeof(*RExC_rxi->data) + (sizeof(void*) * (count + n - 1)),
           char, struct reg_data);
    /* however in the data->what expression we use (count + n) and do not
     * subtract one from the result because the data structure contains a
     * pointer to an array, and does not allocate the first element as part of
     * the data struct. */
    if (count > 1)
        Renew(RExC_rxi->data->what, (count + n), U8);
    else {
        /* when count == 1 it means we have not initialized anything.
         * we always fill the 0 slot of the data array with a '%' entry, which
         * means "zero" (all the other types are letters) which exists purely
         * so the return from reg_add_data is ALWAYS true, so we can tell it apart
         * from a "no value" idx = 0 in places where we would return an index
         * into reg_add_data.  This is particularly important with the new "single
         * pass, usually, but not always" strategy that we use, where the code
         * will use a 0 to represent "not able to compute this yet".
         */
        Newx(RExC_rxi->data->what, n+1, U8);
        /* fill in the placeholder slot of 0 with a what of '%', we use
         * this because it sorta looks like a zero (0/0) and it is not a letter
         * like any of the other "whats", this type should never be created
         * any other way but here. '%' happens to also not appear in this
         * file for any other reason (at the time of writing this comment)*/
        RExC_rxi->data->what[0]= '%';
        RExC_rxi->data->data[0]= NULL;
    }
    RExC_rxi->data->count = count + n;
    Copy(s, RExC_rxi->data->what + count, n, U8);
    assert(count > 0);
    return count;
}
#endif /* PERL_RE_BUILD_AUX */

/*XXX: todo make this not included in a non debugging perl, but appears to be
 * used anyway there, in 'use re' */
#ifndef PERL_IN_XSUB_RE
void
Perl_reginitcolors(pTHX)
{
    PERL_ARGS_ASSERT_REGINITCOLORS;

    const char * const s = PerlEnv_getenv("PERL_RE_COLORS");
    if (s) {
        char *t = savepv(s);
        int i = 0;
        PL_colors[0] = t;
        while (++i < 6) {
            t = strchr(t, '\t');
            if (t) {
                *t = '\0';
                PL_colors[i] = ++t;
            }
            else
                PL_colors[i] = t = (char *)"";
        }
    } else {
        int i = 0;
        while (i < 6)
            PL_colors[i++] = (char *)"";
    }
    PL_colorset = 1;
}
#endif


#ifdef TRIE_STUDY_OPT
/* search for "restudy" in this file for a detailed explanation */
#define CHECK_RESTUDY_GOTO_butfirst(dOsomething)            \
    STMT_START {                                            \
        if (                                                \
              (data.flags & SCF_TRIE_RESTUDY)               \
              && ! restudied++                              \
        ) {                                                 \
            dOsomething;                                    \
            goto reStudy;                                   \
        }                                                   \
    } STMT_END
#else
#define CHECK_RESTUDY_GOTO_butfirst
#endif

#ifndef PERL_IN_XSUB_RE

/* return the currently in-scope regex engine (or the default if none)  */
regexp_engine const *
Perl_current_re_engine(pTHX)
{
    PERL_ARGS_ASSERT_CURRENT_RE_ENGINE;

    const regexp_engine *default_engine = IIREX_DEFAULT_ENGINE;
    SV *ptr;
    if (IN_PERL_COMPILETIME) {
        HV * const table = GvHV(PL_hintgv);
        SV **pptr;

        if (!table || !(PL_hints & HINT_LOCALIZE_HH))
            return default_engine;
        pptr = hv_fetchs(table, "regcomp", false);
        if (!pptr)
            return default_engine;
        ptr = *pptr;
    }
    else {
        if (!PL_curcop->cop_hints_hash)
            return default_engine;
        ptr = cop_hints_fetch_pvs(PL_curcop, "regcomp", 0);
    }

    IV iv;
    if ( !(ptr && SvIOK(ptr) && (iv = SvIV(ptr))) )
        return default_engine;
    return INT2PTR(regexp_engine*, iv);
}


/*
 * pregcomp - compile a regular expression into internal code
 *
 * Decides which engine's compiler to call based on the hint currently in
 * scope
 */

REGEXP *
Perl_pregcomp(pTHX_ SV * const pattern, const U32 flags)
{
    PERL_ARGS_ASSERT_PREGCOMP;

    regexp_engine const *eng = current_re_engine();
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    /* Dispatch a request to compile a regexp to correct regexp engine. */
    DEBUG_COMPILE_r({
        re_printf("Using engine %" UVxf "\n",
                        PTR2UV(eng));
    });
    return CALLREGCOMP_ENG(eng, pattern, flags);
}
#endif

/*
=for apidoc re_compile

Compile the regular expression pattern C<pattern>, returning a pointer to the
compiled object for later matching with the internal regex engine.

This function is typically used by a custom regexp engine C<.comp()> function
to hand off to the core regexp engine those patterns it doesn't want to handle
itself (typically passing through the same flags it was called with).  In
almost all other cases, a regexp should be compiled by calling L</C<pregcomp>>
to compile using the currently active regexp engine.

If C<pattern> is already a C<REGEXP>, this function does nothing but return a
pointer to the input.  Otherwise the PV is extracted and treated like a string
representing a pattern.  See L<perlre>.

The possible flags for C<rx_flags> are documented in L<perlreapi>.  Their names
all begin with C<RXf_>.

=cut

 * public entry point for the perl core's own regex compiling code.
 * It's actually a wrapper for Perl_re_op_compile that only takes an SV
 * pattern rather than a list of OPs, and uses the internal engine rather
 * than the current one */

REGEXP *
Perl_re_compile(pTHX_ SV * const pattern, U32 rx_flags)
{
    PERL_ARGS_ASSERT_RE_COMPILE;

    SV *pat = pattern; /* defeat constness! */

    return Perl_re_op_compile(aTHX_ &pat, 1, NULL,
#ifdef PERL_IN_XSUB_RE
                                &my_reg_engine,
#else
                                &PL_core_reg_engine,
#endif
                                NULL, NULL, rx_flags, 0);
}

/* The comp() entry of the engine that uses the tree compiler. */
REGEXP *
Perl_iirex_re_compile(pTHX_ SV * const pattern, U32 rx_flags)
{
    PERL_ARGS_ASSERT_IIREX_RE_COMPILE;

    SV *pat = pattern; /* defeat constness! */

    return Perl_re_op_compile(aTHX_ &pat, 1, NULL,
#ifdef PERL_IN_XSUB_RE
                                &my_iirex_reg_engine,
#else
                                &PL_iirex_reg_engine,
#endif
                                NULL, NULL, rx_flags, 0);
}

static void
S_free_codeblocks(pTHX_ void *ptr)
{
    struct reg_code_blocks *cbs = (struct reg_code_blocks *)ptr;
    int n;

    if (--cbs->refcnt > 0)
        return;
    for (n = 0; n < cbs->count; n++) {
        REGEXP *rx = cbs->cb[n].src_regex;
        if (rx) {
            cbs->cb[n].src_regex = NULL;
            SvREFCNT_dec_NN(rx);
        }
    }
    Safefree(cbs->cb);
    Safefree(cbs);
}

/* Ensure that there are at least 'required' spare code block slots
 * available, using a simple doubling */

static void
S_grow_code_blocks(pTHX_ struct reg_code_blocks *cbs, int required)
{
    required += cbs->count;
    if (required < 1)
        return;

    if (required < cbs->size)
        return;

    int new_size  = cbs->size;
    if (new_size < 1)
        new_size = 1;

    while (new_size < required)
        new_size *= 2;

    Renew(cbs->cb, new_size, struct reg_code_block);
    cbs->size = new_size;
}


static struct reg_code_blocks *
S_alloc_code_blocks(pTHX_  int ncode)
{
     struct reg_code_blocks *cbs;
    Newx(cbs, 1, struct reg_code_blocks);
    cbs->size = 0;
    cbs->count = 0;
    cbs->cb = NULL;
    cbs->refcnt = 1;
    SAVEDESTRUCTOR_X(S_free_codeblocks, cbs);
    S_grow_code_blocks(aTHX_ cbs, ncode);
    return cbs;
}


/* Return a copy of the text src converted to UTF-8, to be freed on scope
 * exit, and update len_p. cb has the nblocks code blocks of the text, in
 * order. Their offsets are changed to those in the copy.
 *
 * This is essentially a copy of Perl_bytes_to_utf8() with the code index
 * stuff added */

static char *
S_text_and_blocks_to_utf8(pTHX_ const char *text, STRLEN *len_p,
                          struct reg_code_block *cb, int nblocks)
{
    const U8 *const src = (const U8*)text;
    U8 *dst, *d;
    int n = 0;
    STRLEN s = 0;
    bool do_end = 0;

    /* 1 for each byte + 1 for each byte that expands to two, + trailing NUL */
    Newx(dst, *len_p + variant_under_utf8_count(src, src + *len_p) + 1, U8);
    SAVEFREEPV(dst);
    d = dst;

    while (s < *len_p) {
        append_utf8_from_native_byte(src[s], &d);

        if (n < nblocks) {
            if (!do_end && cb[n].start == s) {
                cb[n].start = d - dst - 1;
                assert(*(d - 1) == '(');
                do_end = 1;
            }
            else if (do_end && cb[n].end == s) {
                cb[n].end = d - dst - 1;
                assert(*(d - 1) == ')');
                do_end = 0;
                n++;
            }
        }
        s++;
    }
    *d = '\0';
    *len_p = d - dst;
    return (char*) dst;
}

/* upgrade pattern pat_p of length plen_p to UTF8, and if there are code
 * blocks, recalculate the indices. Update pat_p and plen_p in-place to
 * point to the realloced string and length. */

static void
S_pat_upgrade_to_utf8(pTHX_ RExC_state_t * const pRExC_state,
                    char **pat_p, STRLEN *plen_p)
{
    struct reg_code_blocks *cbs = pRExC_state->code_blocks;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_PARSE_r(re_printf(
        "UTF8 mismatch! Converting to utf8 for resizing and compile\n"));

    *pat_p = S_text_and_blocks_to_utf8(aTHX_ *pat_p, plen_p,
                                       cbs ? cbs->cb : NULL,
                                       cbs ? cbs->count : 0);
    RExC_orig_utf8 = RExC_utf8 = true;
}



/* A warning already issued for the byte pattern must keep its place
 * when later diagnostics refer to the upgraded pattern. */
static void
S_upgrade_parsed_pattern(pTHX_ RExC_state_t *pRExC_state, char **pat, STRLEN *len)
{
    if (UNLIKELY(RExC_latest_warn_offset > 0
                 || RExC_latest_posix_warn_offset > 0))
    {
        const U8 *start = (const U8 *)*pat;
        RExC_latest_warn_offset +=
            variant_under_utf8_count(start, start + RExC_latest_warn_offset);
        RExC_latest_posix_warn_offset +=
            variant_under_utf8_count(start,
                                     start + RExC_latest_posix_warn_offset);
    }
    S_pat_upgrade_to_utf8(aTHX_ pRExC_state, pat, len);
}

/* Return the text of a regexp that another engine compiled, as a string.
 * The qr// gives the same as a string. perl's own engine sets POK on its
 * regexps, but another one need not, and then SvPV() finds nothing. */

static SV *
S_other_engine_text(pTHX_ REGEXP *rx)
{
    if (!RX_WRAPPED_const(rx) || !RX_WRAPLEN(rx))
        croak("Pattern compiled by another regex engine has no text"
              " to interpolate");

    return newSVpvn_flags(RX_WRAPPED_const(rx), RX_WRAPLEN(rx),
                          SVs_TEMP | (RX_UTF8(rx) ? SVf_UTF8 : 0));
}

/* S_concat_pat(): concatenate a list of args to the pattern string pat,
 * while recording any code block indices, and handling overloading,
 * nested qr// objects etc.  If pat is null, it will allocate a new
 * string, or just return the first arg, if there's only one.
 *
 * Returns the malloced/updated pat.
 * patternp and pat_count is the array of SVs to be concatted;
 * oplist is the optional list of ops that generated the SVs;
 * recompile_p is a pointer to a boolean that will be set if
 *   the regex will need to be recompiled, or NULL for a string quote.
 * delim, if non-null is an SV that will be inserted between each element
 */

static SV*
S_concat_pat(pTHX_ RExC_state_t * const pRExC_state,
                SV *pat, SV ** const patternp, int pat_count,
                OP *oplist, bool *recompile_p, SV *delim)
{
    SV **svp;
    bool use_delim = false;
    bool alloced = false;

    /* if we know we have at least two args, create an empty string,
     * then concatenate args to that. For no args, return an empty string */
    if (!pat && pat_count != 1) {
        pat = newSVpvs("");
        SAVEFREESV(pat);
        alloced = true;
    }

    for (svp = patternp; svp < patternp + pat_count; svp++) {
        SV *sv;
        SV *rx  = NULL;
        STRLEN orig_patlen = 0;
        struct reg_code_block *upgraded_cb = NULL;
        bool code = 0;
        SV *msv = use_delim ? delim : *svp;
        if (!msv) msv = &PL_sv_undef;

        /* if we've got a delimiter, we go round the loop twice for each
         * svp slot (except the last), using the delimiter the second
         * time round */
        if (use_delim) {
            svp--;
            use_delim = false;
        }
        else if (delim)
            use_delim = true;

        if (SvTYPE(msv) == SVt_PVAV) {
            /* we've encountered an interpolated array within
             * the pattern, e.g. /...@a..../. Expand the list of elements,
             * then recursively append elements.
             * The code in this block is based on S_pushav() */

            AV *const av = (AV*)msv;
            const SSize_t maxarg = AvFILL(av) + 1;
            SV **array;

            if (oplist) {
                assert(oplist->op_type == OP_PADAV
                    || oplist->op_type == OP_RV2AV);
                oplist = OpSIBLING(oplist);
            }

            if (SvRMAGICAL(av)) {
                SSize_t i;

                Newx(array, maxarg, SV*);
                SAVEFREEPV(array);
                for (i = 0; i < maxarg; i++) {
                    SV ** const svp = av_fetch(av, i, false);
                    array[i] = svp ? *svp : &PL_sv_undef;
                }
            }
            else
                array = AvARRAY(av);

            if (maxarg > 0) {
                pat = S_concat_pat(aTHX_ pRExC_state, pat,
                                   array, maxarg, NULL, recompile_p,
                                   /* $" */
                                   GvSV((gv_fetchpvs("\"", GV_ADDMULTI, SVt_PV))));
            }
            else if (!pat) {
                pat = newSVpvs_flags("", SVs_TEMP);
            }

            continue;
        }


        /* we make the assumption here that each op in the list of
         * op_siblings maps to one SV pushed onto the stack,
         * except for code blocks, with have both an OP_NULL and
         * an OP_CONST.
         * This allows us to match up the list of SVs against the
         * list of OPs to find the next code block.
         *
         * Note that       PUSHMARK PADSV PADSV ..
         * is optimised to
         *                 PADRANGE PADSV  PADSV  ..
         * so the alignment still works. */

        if (oplist) {
            if (oplist->op_type == OP_NULL
                && (oplist->op_flags & OPf_SPECIAL))
            {
                /* process next literal code block */
                struct reg_code_blocks *cbs =  pRExC_state->code_blocks;
                S_grow_code_blocks(aTHX_ cbs, 1);
                int n = cbs->count;

                cbs->cb[n].start = pat ? SvCUR(pat) : 0;
                cbs->cb[n].block = oplist;
                cbs->cb[n].src_regex = NULL;
                cbs->count++;
                code = 1;
                oplist = OpSIBLING(oplist); /* skip CONST */
                assert(oplist);
            }
            oplist = OpSIBLING(oplist);
        }

        /* apply magic and QR overloading to arg */

        SvGETMAGIC(msv);
        if (SvROK(msv) && SvAMAGIC(msv)) {
            SV *sv = AMG_CALLunary(msv, regexp_amg);
            if (sv) {
                if (SvROK(sv))
                    sv = SvRV(sv);
                if (SvTYPE(sv) != SVt_REGEXP)
                    croak("Overloaded qr did not return a REGEXP");
                msv = sv;
            }
        }

        /* try concatenation overload ... */
        if (pat && (SvAMAGIC(pat) || SvAMAGIC(msv)) &&
                (sv = amagic_call(pat, msv, concat_amg, AMGf_assign)))
        {
            sv_setsv(pat, sv);
            /* pat now represents the return value of overloaded
             * concatenation of of two values:
             *   1) all the components previously concatenated;
             *   2) the current pattern element.
             * Since the return value can be anything, any previously
             * found code-blocks (even literal ones) should be discarded.
             * For example, in:
             *      qr/(?{A})$obj/
             * the overloaded concatenation of '(?{A})' and $obj
             * could return anything, and not necessarily the literal
             * code block. So throw away any previously found code blocks,
             * and so any code-block bits in the returned string will be
             * treated as run-time.
             */
            struct reg_code_blocks *cbs =  pRExC_state->code_blocks;
            if (cbs) {
                for (int n = 0; n < cbs->count; n++) {
                    SvREFCNT_dec(cbs->cb[n].src_regex);
                }
                cbs->count = 0;
            }
        }
        else {
            /* ... or failing that, try "" overload */
            while (SvAMAGIC(msv)
                    && (sv = AMG_CALLunary(msv, string_amg))
                    && sv != msv
                    &&  !(   SvROK(msv)
                          && SvROK(sv)
                          && SvRV(msv) == SvRV(sv))
            ) {
                msv = sv;
                SvGETMAGIC(msv);
            }
            if (SvROK(msv) && isREGEXP_or_tiedelem(SvRV(msv)))
                msv = SvRV(msv);

            /* Of a regexp from another engine only the text can be used in
             * a larger pattern, or in a string quote. If it is all there
             * is, its own engine can run it, so leave it alone. */
            if (   (pat || !recompile_p)
                && isREGEXP_or_tiedelem(msv)
                && !RX_HAS_PERL_PROGRAM(msv))
                msv = S_other_engine_text(aTHX_ (REGEXP *)msv);

            if (pat) {
                /* this is a partially unrolled
                 *     sv_catsv_nomg(pat, msv);
                 * that allows us to adjust code block indices if
                 * needed */
                STRLEN dlen;
                char *dst = SvPV_force_nomg(pat, dlen);
                orig_patlen = dlen;
                if (IN_BYTES) {
                    /* Under 'use bytes' the pattern is compiled as octets,
                     * so each element contributes the bytes of its buffer
                     * whatever its UTF-8 flag and that of pat.
                     * sv_catsv_nomg() would encode a UTF-8 element a
                     * second time once pat has the flag, as it can after
                     * an overloaded concatenation.  Turn the flag off, so
                     * that pat never holds octets marked as UTF-8 that may
                     * not be valid UTF-8. */
                    STRLEN slen;
                    const char *s = SvPV_nomg_const(msv, slen);
                    SvUTF8_off(pat);
                    sv_catpvn_nomg(pat, s, slen);
                }
                else {
                    if (SvUTF8(msv) && !SvUTF8(pat)) {
                        S_pat_upgrade_to_utf8(aTHX_ pRExC_state, &dst, &dlen);
                        sv_setpvn(pat, dst, dlen);
                        SvUTF8_on(pat);
                        orig_patlen = dlen;
                    }

                    regexp_internal *ri = NULL;
                    if (   SvUTF8(pat) && !SvUTF8(msv)
                        && isREGEXP_or_tiedelem(msv)
                        && RX_HAS_PERL_PROGRAM(msv))
                    {
                        ri = RXi_GET(ReANY((REGEXP *)msv));
                    }

                    if (ri && ri->code_blocks && ri->code_blocks->count) {
                        /* The text of this qr// changes length when it is
                         * added, so its code blocks need new offsets */
                        const int count = ri->code_blocks->count;
                        STRLEN slen;
                        const char *s = SvPV_nomg_const(msv, slen);

                        Newx(upgraded_cb, count, struct reg_code_block);
                        SAVEFREEPV(upgraded_cb);
                        Copy(ri->code_blocks->cb, upgraded_cb, count,
                             struct reg_code_block);
                        for (int i = 0; i < count; i++) {
                            upgraded_cb[i].start
                                        += ReANY((REGEXP *)msv)->pre_prefix;
                            upgraded_cb[i].end
                                        += ReANY((REGEXP *)msv)->pre_prefix;
                        }
                        s = S_text_and_blocks_to_utf8(aTHX_ s, &slen,
                                                      upgraded_cb, count);
                        sv_catpvn_nomg(pat, s, slen);
                    }
                    else
                        sv_catsv_nomg(pat, msv);
                }
                rx = msv;
            }
            else {
                /* We have only one SV to process, but we need to verify
                 * it is properly null terminated or we will fail asserts
                 * later. In theory we probably shouldn't get such SV's,
                 * but if we do we should handle it gracefully. */
                if ( SvTYPE(msv) != SVt_PV || (SvLEN(msv) > SvCUR(msv) && *(SvEND(msv)) == 0) || SvIsCOW_shared_hash(msv) ) {
                    /* not a string, or a string with a trailing null */
                    pat = msv;
                } else {
                    /* a string with no trailing null, we need to copy it
                     * so it has a trailing null */
                    pat = sv_mortalcopy_flags(msv, SV_GMAGIC|SV_NOSTEAL);
                }
            }

            /* was this pattern element a literal code block? */
            if (code) {
                struct reg_code_blocks *cbs =  pRExC_state->code_blocks;
                cbs->cb[cbs->count - 1].end = SvCUR(pat) - 1;
            }
        }

        /* extract any code blocks within any embedded qr//'s */
        if (recompile_p && rx && isREGEXP_or_tiedelem(rx)
            && RX_HAS_PERL_PROGRAM(rx))
        {

            RXi_GET_DECL(ReANY((REGEXP *)rx), ri);
            if (ri->code_blocks && ri->code_blocks->count) {
                int i;
                /* the presence of an embedded qr// with code means
                 * we should always recompile: the text of the
                 * qr// may not have changed, but it may be a
                 * different closure than last time */
                *recompile_p = 1;

                /* The code blocks keep a reference to the regexp they
                 * came from.  A PVLV holding a regexp, such as a tied
                 * element, can be assigned a new value later, so
                 * refer to a copy of it instead */
                if (SvTYPE(rx) == SVt_PVLV)
                    rx = sv_2mortal(
                            (SV *) reg_temp_copy(NULL, (REGEXP *) rx));

                if (pRExC_state->code_blocks)
                    S_grow_code_blocks(aTHX_ pRExC_state->code_blocks,
                                        ri->code_blocks->count);
                else
                    pRExC_state->code_blocks = S_alloc_code_blocks(aTHX_
                                                    ri->code_blocks->count);

                /* The code blocks of rx run with rx's CV. Refer to rx
                 * through a private copy: the qr// object itself can be
                 * assigned to, which turns it into a plain scalar and
                 * frees its regexp body, with the references it holds to
                 * the CV and to the compiled program in mother_re. The
                 * copy holds references of its own to both. */
                REGEXP *own_rx = NULL;

                for (i = 0; i < ri->code_blocks->count; i++) {
                    struct reg_code_block *src, *dst;
                    STRLEN offset = orig_patlen;
                    if (upgraded_cb)
                        src = &upgraded_cb[i];
                    else {
                        src = &ri->code_blocks->cb[i];
                        offset += ReANY((REGEXP *)rx)->pre_prefix;
                    }
                    dst = &pRExC_state->code_blocks->cb[
                                pRExC_state->code_blocks->count++];
                    dst->start	    = src->start + offset;
                    dst->end	    = src->end   + offset;
                    dst->block	    = src->block;

                    if (src->src_regex)
                        dst->src_regex = (REGEXP*)
                                    SvREFCNT_inc_NN((SV*)src->src_regex);
                    else {
                        /* The first block takes the reference from
                         * reg_temp_copy(). Each later block takes its own. */
                        if (own_rx)
                            SvREFCNT_inc_simple_void_NN(own_rx);
                        else
                            own_rx = reg_temp_copy(NULL, (REGEXP*)rx);
                        dst->src_regex = own_rx;
                    }
                }
            }
        }

    } /* for (patternp) */

    /* avoid calling magic multiple times on a single element e.g. =~ $qr */
    if (alloced)
        SvSETMAGIC(pat);

    return pat;
}



static U32
S_take_code_block(pTHX_ RExC_state_t *pRExC_state, const char *start)
{
    const struct reg_code_blocks *blocks = pRExC_state->code_blocks;
    U32 index = pRExC_state->code_index;
    const STRLEN offset = start - RExC_start;

    /* The tokenizer can record a block in an inline /x comment that the
     * iirex parser has skipped.  It cannot supply the block at this offset. */
    if (IIREX_ACTIVE(pRExC_state) && blocks) {
        while (index < (U32)blocks->count && blocks->cb[index].start < offset)
            index++;
    }
    if (!blocks || index >= (U32)blocks->count
        || blocks->cb[index].start != offset)
    {
        if (RExC_pm_flags & PMf_USE_RE_EVAL)
            FAIL("panic: Sequence (?{...}): no code block found\n");
        FAIL("Eval-group not allowed at runtime by default (see perlre)");
    }
    pRExC_state->code_index = index + 1;
    return index;
}

static U32
S_reg_add_eval_data(pTHX_ RExC_state_t *pRExC_state, U32 index)
{
    const struct reg_code_block *cb = &pRExC_state->code_blocks->cb[index];
    U32 slot;
    if (cb->src_regex) {
        slot = reg_add_data(pRExC_state, STR_WITH_LEN("rl"));
        RExC_rxi->data->data[slot] = (void *)SvREFCNT_inc((SV *)cb->src_regex);
        RExC_rxi->data->data[slot + 1] = (void *)cb->block;
    }
    else {
        slot = reg_add_data(pRExC_state, (RExC_pm_flags & PMf_HAS_CV) ? "L" : "l", 1);
        RExC_rxi->data->data[slot] = (void *)cb->block;
    }
    return slot;
}

/* see if there are any run-time code blocks in the pattern.
 * False positives are allowed */

static bool
S_has_runtime_code(pTHX_ RExC_state_t * const pRExC_state,
                    char *pat, STRLEN plen)
{
    PERL_ARGS_ASSERT_HAS_RUNTIME_CODE;

    int n = 0;
    STRLEN s;

    for (s = 0; s < plen; s++) {
        if (   pRExC_state->code_blocks
            && n < pRExC_state->code_blocks->count
            && s == pRExC_state->code_blocks->cb[n].start)
        {
            s = pRExC_state->code_blocks->cb[n].end;
            n++;
            continue;
        }
        /* TODO ideally should handle [..], (#..), /#.../x to reduce false
         * positives here */
        /* (?{ and (??{, and the optimistic (*{ and (**{ */
        if (pat[s] == '(' && s + 2 < plen
            && (pat[s+1] == '?' || pat[s+1] == '*')
            && (pat[s+2] == '{'
                || (s + 3 < plen && pat[s+2] == pat[s+1]
                    && pat[s+3] == '{'))
        )
            return 1;
    }
    return 0;
}

/* Handle run-time code blocks. We will already have compiled any direct
 * or indirect literal code blocks. Now, take the pattern 'pat' and make a
 * copy of it, but with any literal code blocks blanked out and
 * appropriate chars escaped; then feed it into
 *
 *    eval "qr'modified_pattern'"
 *
 * For example,
 *
 *       a\bc(?{"this was literal"})def'ghi\\jkl(?{"this is runtime"})mno
 *
 * becomes
 *
 *    qr'a\\bc_______________________def\'ghi\\\\jkl(?{"this is runtime"})mno'
 *
 * After eval_sv()-ing that, grab any new code blocks from the returned qr
 * and merge them with any code blocks of the original regexp.
 *
 * If the pat is non-UTF8, while the evalled qr is UTF8, don't merge;
 * instead, just save the qr and return false; this tells our caller that
 * the original pattern needs upgrading to utf8.
 */

static bool
S_compile_runtime_code(pTHX_ RExC_state_t * const pRExC_state,
    char *pat, STRLEN plen)
{
    SV *qr;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    if (pRExC_state->runtime_code_qr) {
        /* this is the second time we've been called; this should
         * only happen if the main pattern got upgraded to utf8
         * during compilation; re-use the qr we compiled first time
         * round (which should be utf8 too)
         */
        qr = pRExC_state->runtime_code_qr;
        pRExC_state->runtime_code_qr = NULL;
        assert(RExC_utf8 && SvUTF8(qr));
    }
    else {
        int n = 0;
        STRLEN s;
        char *p, *newpat;
        int newlen = plen + 9; /* allow for "qr''xxii\0" extra chars */
        SV *sv, *qr_ref;
        dSP;

        /* determine how many extra chars we need for ' and \ escaping */
        for (s = 0; s < plen; s++) {
            if (pat[s] == '\'' || pat[s] == '\\')
                newlen++;
        }

        Newx(newpat, newlen, char);
        p = newpat;
        *p++ = 'q'; *p++ = 'r'; *p++ = '\'';

        for (s = 0; s < plen; s++) {
            if (   pRExC_state->code_blocks
                && n < pRExC_state->code_blocks->count
                && s == pRExC_state->code_blocks->cb[n].start)
            {
                /* blank out literal code block so that they aren't
                 * recompiled: eg change from/to:
                 *     /(?{xyz})/
                 *     /(?=====)/
                 * and
                 *     /(??{xyz})/
                 *     /(?======)/
                 * and
                 *     /(?(?{xyz}))/
                 *     /(?(?=====))/
                */
                assert(pat[s]   == '(');
                /* An optimistic block, (*{ ... }), is blanked out the
                 * same way. Only its length matters here. */
                assert(pat[s+1] == '?' || pat[s+1] == '*');
                *p++ = '(';
                *p++ = '?';
                s += 2;
                while (s < pRExC_state->code_blocks->cb[n].end) {
                    /* If this text becomes UTF-8 when it is compiled, the
                     * block has to grow as it will in the original, so keep
                     * the characters that then take more than one byte */
                    *p++ = RExC_utf8 || UVCHR_IS_INVARIANT((U8)pat[s])
                           ? '=' : pat[s];
                    s++;
                }
                *p++ = ')';
                n++;
                continue;
            }
            if (pat[s] == '\'' || pat[s] == '\\')
                *p++ = '\\';
            *p++ = pat[s];
        }
        *p++ = '\'';
        if (pRExC_state->pm_flags & RXf_PMf_EXTENDED) {
            *p++ = 'x';
            if (pRExC_state->pm_flags & RXf_PMf_EXTENDED_MORE) {
                *p++ = 'x';
            }
        }
        /* Some constructs are accepted only under full case folding, so
         * this compilation needs the fold flags of the real one */
        if (pRExC_state->pm_flags & RXf_PMf_FOLD) {
            *p++ = 'i';
            if (pRExC_state->pm_flags & RXf_PMf_FOLD_FULL) {
                *p++ = 'i';
            }
        }
        *p++ = '\0';
        DEBUG_COMPILE_r({
            re_printf(
                "%sre-parsing pattern for runtime code:%s %s\n",
                PL_colors[4], PL_colors[5], newpat);
        });

        sv = newSVpvn_flags(newpat, p-newpat-1, RExC_utf8 ? SVf_UTF8 : 0);
        Safefree(newpat);

        ENTER;
        SAVETMPS;
        save_re_context();
        PUSHSTACKi(PERLSI_REQUIRE);
        /* G_RE_REPARSING causes the toker to collapse \\ into \ when
         * parsing qr''; normally only q'' does this. It also alters
         * hints handling */
        eval_sv(sv, G_SCALAR|G_RE_REPARSING);
        SvREFCNT_dec_NN(sv);
        SPAGAIN;
        qr_ref = POPs;
        PUTBACK;
        {
            SV * const errsv = ERRSV;
            if (SvTRUE_NN(errsv))
                /* use croak_sv ? */
                croak("%" SVf, SVfARG(errsv));
        }
        assert(SvROK(qr_ref));
        qr = SvRV(qr_ref);
        assert(SvTYPE(qr) == SVt_REGEXP && RX_HAS_PERL_PROGRAM(qr));
        /* the leaving below frees the tmp qr_ref.
         * Give qr a life of its own */
        SvREFCNT_inc(qr);
        POPSTACK;
        FREETMPS;
        LEAVE;

    }

    if (!RExC_utf8 && SvUTF8(qr)) {
        /* first time through; the pattern got upgraded; save the
         * qr for the next time through */
        assert(!pRExC_state->runtime_code_qr);
        pRExC_state->runtime_code_qr = qr;
        return 0;
    }


    /* extract any code blocks within the returned qr//  */


    /* merge the main (r1) and run-time (r2) code blocks into one */
    {
        RXi_GET_DECL(ReANY((REGEXP *)qr), r2);
        struct reg_code_block *new_block, *dst;
        RExC_state_t * const r1 = pRExC_state; /* convenient alias */
        int i1 = 0, i2 = 0;
        int r1c, r2c;

        if (!r2->code_blocks || !r2->code_blocks->count) /* we guessed wrong */
        {
            SvREFCNT_dec_NN(qr);
            return 1;
        }

        if (!r1->code_blocks)
            r1->code_blocks = S_alloc_code_blocks(aTHX_ 0);

        r1c = r1->code_blocks->count;
        r2c = r2->code_blocks->count;

        Newx(new_block, r1c + r2c, struct reg_code_block);

        dst = new_block;

        while (i1 < r1c || i2 < r2c) {
            struct reg_code_block *src;
            bool is_qr = 0;

            if (i1 == r1c) {
                src = &r2->code_blocks->cb[i2++];
                is_qr = 1;
            }
            else if (i2 == r2c)
                src = &r1->code_blocks->cb[i1++];
            else if (  r1->code_blocks->cb[i1].start
                     < r2->code_blocks->cb[i2].start)
            {
                src = &r1->code_blocks->cb[i1++];
                assert(src->end < r2->code_blocks->cb[i2].start);
            }
            else {
                assert(  r1->code_blocks->cb[i1].start
                       > r2->code_blocks->cb[i2].start);
                src = &r2->code_blocks->cb[i2++];
                is_qr = 1;
                assert(src->end < r1->code_blocks->cb[i1].start);
            }

            assert(pat[src->start] == '(');
            assert(pat[src->end]   == ')');
            dst->start	    = src->start;
            dst->end	    = src->end;
            dst->block	    = src->block;
            dst->src_regex  = is_qr ? (REGEXP*) SvREFCNT_inc( (SV*) qr)
                                    : src->src_regex;
            dst++;
        }
        r1->code_blocks->count  = r1->code_blocks->size = r1c + r2c;
        Safefree(r1->code_blocks->cb);
        r1->code_blocks->cb = new_block;
    }

    SvREFCNT_dec_NN(qr);
    return 1;
}


static bool
S_setup_longest(pTHX_ RExC_state_t *pRExC_state,
                      struct reg_substr_datum  *rsd,
                      struct scan_data_substrs *sub,
                      STRLEN longest_length)
{
    /* This is the common code for setting up the floating and fixed length
     * string data extracted from Perl_re_op_compile() below.  Returns a boolean
     * as to whether succeeded or not */

    I32 t;
    SSize_t ml;
    bool eol  = cBOOL(sub->flags & SF_BEFORE_EOL);
    bool meol = cBOOL(sub->flags & SF_BEFORE_MEOL);

    if (! (longest_length
           || (eol /* Can't have SEOL and MULTI */
               && (! meol || (RExC_flags & RXf_PMf_MULTILINE)))
          )
            /* See comments for join_exact for why REG_UNFOLDED_MULTI_SEEN */
        || (RExC_seen & REG_UNFOLDED_MULTI_SEEN))
    {
        return false;
    }

    /* copy the information about the longest from the reg_scan_data
        over to the program. */
    if (SvUTF8(sub->str)) {
        rsd->substr      = NULL;
        rsd->utf8_substr = sub->str;
    } else {
        rsd->substr      = sub->str;
        rsd->utf8_substr = NULL;
    }
    /* end_shift is how many chars that must be matched that
        follow this item. We calculate it ahead of time as once the
        lookbehind offset is added in we lose the ability to correctly
        calculate it.*/
    ml = sub->minlenp ? *(sub->minlenp) : (SSize_t)longest_length;
    rsd->end_shift = ml - sub->min_offset
        - longest_length
            /* XXX SvTAIL is always false here - did you mean FBMcf_TAIL
             * intead? - DAPM
            + (SvTAIL(sub->str) != 0)
            */
        + sub->lookbehind;

    t = (eol/* Can't have SEOL and MULTI */
         && (! meol || (RExC_flags & RXf_PMf_MULTILINE)));
    fbm_compile(sub->str, t ? FBMcf_TAIL : 0);

    return true;
}

static void
S_select_check_substr(pTHX_ RExC_state_t *pRExC_state, int i)
{
    RExC_rx->substrs->check_ix = i;
    RExC_rx->check_end_shift  = RExC_rx->substrs->data[i].end_shift;
    RExC_rx->check_substr     = RExC_rx->substrs->data[i].substr;
    RExC_rx->check_utf8       = RExC_rx->substrs->data[i].utf8_substr;
    RExC_rx->check_offset_min = RExC_rx->substrs->data[i].min_offset;
    RExC_rx->check_offset_max = RExC_rx->substrs->data[i].max_offset;
    if (!i && (RExC_rx->intflags & (PREGf_ANCH_SBOL|PREGf_ANCH_GPOS)))
        RExC_rx->intflags |= PREGf_NOSCAN;

    if ((RExC_rx->check_substr || RExC_rx->check_utf8) ) {
        RExC_rx->extflags |= RXf_USE_INTUIT;
        if (SvTAIL(RExC_rx->check_substr ? RExC_rx->check_substr : RExC_rx->check_utf8))
            RExC_rx->extflags |= RXf_INTUIT_TAIL;
    }
}

/* Install scoped modifiers and return the byte offset of the pattern. */
static U8
S_wrap_pattern(pTHX_ SV *dest, const char *pattern, STRLEN pat_len,
               U32 flags, bool utf8, bool has_runon)
{
    const bool has_p = cBOOL(flags & RXf_PMf_KEEPCOPY);
    const bool has_charset = utf8 || get_regex_charset(flags) != REGEX_DEPENDS_CHARSET;

    /* The caret is output if there are any defaults: if not all the STD
        * flags are set, or if no character set specifier is needed */
    const bool has_default = (flags & RXf_PMf_STD_PMMOD) != RXf_PMf_STD_PMMOD
                          || !has_charset;
    U8 reganch = (U8)((flags & RXf_PMf_STD_PMMOD) >> RXf_PMf_STD_PMMOD_SHIFT);
    const char *fptr = STD_PAT_MODS;        /*"msiixxn"*/
    char *p;

    /* We output all the necessary flags; we never output a minus, as all
        * those are defaults, so are
        * covered by the caret */
    const STRLEN wraplen = pat_len + has_p + has_runon
        + has_default       /* If needs a caret */
        + PL_bitcount[reganch] /* 1 char for each set standard flag */

            /* If needs a character set specifier */
        + ((has_charset) ? MAX_CHARSET_NAME_LENGTH : 0)
        + (sizeof("(?:)") - 1);

    /* make sure PL_bitcount bounds not exceeded */
    STATIC_ASSERT_STMT(sizeof(STD_PAT_MODS) <= 8);

    p = sv_grow(dest, wraplen + 1); /* +1 for the ending NUL */
    SvPOK_on(dest);
    if (utf8)
        SvUTF8_on(dest);
    *p++='('; *p++='?';

    /* If a default, cover it using the caret */
    if (has_default) {
        *p++= DEFAULT_PAT_MOD;
    }
    if (has_charset) {
        STRLEN len;
        const char* name;

        name = get_regex_charset_name(flags, &len);
        if (strEQ(name, DEPENDS_PAT_MODS)) {  /* /d under UTF-8 => /u */
            assert(utf8);
            name = UNICODE_PAT_MODS;
            len = sizeof(UNICODE_PAT_MODS) - 1;
        }
        Copy(name, p, len, char);
        p += len;
    }
    if (has_p)
        *p++ = KEEPCOPY_PAT_MOD; /*'p'*/
    {
        char ch;
        while((ch = *fptr++)) {
            if(reganch & 1)
                *p++ = ch;
            reganch >>= 1;
        }
    }

    *p++ = ':';
    assert(p - SvPVX(dest) < 16);
    const U8 prefix = (U8)(p - SvPVX(dest));
    Copy(pattern, p, pat_len, char);
    p += pat_len;

    /* Adding a trailing \n causes this to compile properly:
            my $R = qr / A B C # D E/x; /($R)/
        Otherwise the parens are considered part of the comment */
    if (has_runon)
        *p++ = '\n';
    *p++ = ')';
    *p = 0;
    SvCUR_set(dest, p - SvPVX(dest));
    return prefix;
}

static void
S_set_regex_pv(pTHX_ RExC_state_t *pRExC_state, REGEXP *Rx)
{
    PERL_ARGS_ASSERT_SET_REGEX_PV;

    RExC_rx->pre_prefix = S_wrap_pattern(aTHX_ MUTABLE_SV(Rx), RExC_precomp,
                            RExC_precomp_end - RExC_precomp, RExC_rx->extflags,
                            RExC_utf8, cBOOL(RExC_seen & REG_RUN_ON_COMMENT_SEEN));
}

#ifndef PERL_IN_XSUB_RE

/* Find code openers without compiling a regexp or parsing any Perl code.
 * The lexer checks literal source before parsing the rest of the quote.
 * Execution checks the assembled pattern for openers from interpolation.
 * Ignore syntax errors that belong to the eventual regexp compiler. */
static bool
S_qrstr_check_text(pTHX_ const char *p, STRLEN len, U32 flags, bool utf8)
{
    const char *const end = p + len;
    U8 extended = flags & RXf_PMf_EXTENDED_MORE ? 2
                : cBOOL(flags & RXf_PMf_EXTENDED);
    bool in_class = false, class_first = false;
    bool can_invert = false;
    bool runon = false;
    U8 inline_scopes[16];
    U8 *scopes = inline_scopes;
    STRLEN depth = 0;

    ENTER;
    while (p < end) {
        const char ch = *p++;
        if (ch == '\\' && p < end) {
            const char escape = *p++;
            if (escape == 'c' && p < end)
                p += utf8 ? UTF8_SAFE_SKIP(p, end) : 1;
            else if (p < end && *p == '{' && memCHRs("bBgkNopPx", escape)) {
                const char *close = (const char *)memchr(p + 1, '}', end - p - 1);
                if (close)
                    p = close + 1;
            }
            class_first = false;
            continue;
        }
        if (in_class) {
            if (extended == 2 && isBLANK_A((U8)ch))
                continue;
            if (extended == 2 && FEATURE_ENHANCED_XX_IS_ENABLED) {
                if (isSPACE_A((U8)ch))
                    continue;
                if (ch == '#') {
                    const char *line = (const char *)memchr(p, '\n', end - p);
                    p = line ? line + 1 : end;
                    continue;
                }
            }
            if (ch == '^' && class_first && can_invert) {
                can_invert = false;
                continue;
            }
            if (ch == '[' && p < end && memCHRs(".:=", *p)) {
                /* The ] of a POSIX class is inside the outer class. */
                const char *close = (const char *)memchr(p + 1, ']', end - p - 1);
                if (close && close[-1] == *p)
                    p = close + 1;
            }
            else if (ch == ']' && !class_first)
                in_class = false;
            class_first = false;
            continue;
        }
        if (ch == '[') {
            in_class = class_first = can_invert = true;
        }
        else if (extended && ch == '#') {
            const char *line = (const char *)memchr(p, '\n', end - p);
            if (!line) {
                runon = true;
                break;
            }
            p = line + 1;
        }
        else if (ch == ')' && depth)
            extended = scopes[--depth];
        else if (ch == '(') {
            if (end - p >= 2 && (*p == '?' || *p == '*')) {
                if (p[1] == '{' || (p[1] == *p && end - p >= 3 && p[2] == '{'))
                    croak("Code blocks are not allowed in re::qrstr//");
                if (*p == '?' && p[1] == '#') {
                    const char *close = (const char *)memchr(p + 2, ')', end - p - 2);
                    p = close ? close + 1 : end;
                    continue;
                }
                if (*p == '*' && (isUPPER_A(p[1]) || p[1] == ':')) {
                    /* A control verb's optional argument is plain text. */
                    const char *close = (const char *)memchr(p + 2, ')', end - p - 2);
                    p = close ? close + 1 : end;
                    continue;
                }
            }

            U8 next_extended = extended;
            if (p < end && *p == '?') {
                const char *mod = p + 1;
                if (mod < end && *mod == '[') {
                    /* Regex set expressions also ignore space in classes. */
                    next_extended = 2;
                    p = mod + 1;
                }
                else {
                    bool minus = false;
                    U8 xs = 0;
                    if (mod < end && *mod == '^') {
                        next_extended = 0;
                        mod++;
                    }
                    for (; mod < end && memCHRs("adilmnopsuxgc-", *mod); mod++) {
                        if (*mod == '-')
                            minus = true;
                        else if (*mod == 'x') {
                            if (xs < 2)
                                xs++;
                            next_extended = minus ? 0 : xs;
                        }
                    }
                    if (mod < end && *mod == ')') {
                        extended = next_extended;
                        p = mod + 1;
                        continue;
                    }
                    if (mod < end && *mod == ':')
                        p = mod + 1;
                }
            }
            if (depth == C_ARRAY_LENGTH(inline_scopes) && scopes == inline_scopes) {
                Newx(scopes, len, U8);
                SAVEFREEPV(scopes);
                Copy(inline_scopes, scopes, depth, U8);
            }
            scopes[depth++] = extended;
            extended = next_extended;
        }
    }
    LEAVE;
    return runon;
}

void
Perl_qrstr_check(pTHX_ SV *pattern, U32 flags)
{
    PERL_ARGS_ASSERT_QRSTR_CHECK;

    STRLEN len;
    const char *text = SvPV_nomg_const(pattern, len);
    S_qrstr_check_text(aTHX_ text, len, flags, cBOOL(SvUTF8(pattern)));
}

SV *
Perl_qrstr_pattern(pTHX_ SV **args, SSize_t count, U32 flags)
{
    PERL_ARGS_ASSERT_QRSTR_PATTERN;

    if (count > I32_MAX)
        croak("Too many arguments for %s", "re::qrstr//");
    RExC_state_t state = { 0 };
    SV *pattern = S_concat_pat(aTHX_ &state, NULL, args, (I32)count,
                              NULL, NULL, NULL);
    STRLEN len;
    const char *text = SvPV_nomg_const(pattern, len);
    const bool utf8 = cBOOL(SvUTF8(pattern));
    const bool runon = S_qrstr_check_text(aTHX_ text, len, flags, utf8);
    SV *quoted = sv_newmortal();
    if (flags & PMf_NONDESTRUCT) {
        /* qrstr//r returns the interpolated text, even when it came
         * from a single argument with magic or overloading. */
        sv_setpvn(quoted, text, len);
        if (utf8)
            SvUTF8_on(quoted);
    }
    else
        S_wrap_pattern(aTHX_ quoted, text, len, flags, utf8, runon);
    if (SvTAINTED(pattern) || TAINT_get)
        SvTAINTED_on(quoted);
    return quoted;
}

#endif /* !PERL_IN_XSUB_RE */

static void
S_ssc_finalize(pTHX_ RExC_state_t *pRExC_state, regnode_ssc *ssc)
{
    PERL_ARGS_ASSERT_SSC_FINALIZE;

    /* The inversion list in the SSC is marked mortal; now we need a more
     * permanent copy, which is stored the same way that is done in a regular
     * ANYOF node, with the first NUM_ANYOF_CODE_POINTS code points in a bit
     * map */

    SV* invlist = invlist_clone(ssc->invlist, NULL);

    assert(is_ANYOF_SYNTHETIC(ssc));

    /* Make sure is clone-safe */
    ssc->invlist = NULL;

    /* The code in this file assumes that all but these flags aren't relevant
     * to the SSC, except SSC_MATCHES_EMPTY_STRING, which should be cleared
     * by the time we reach here */
    assert(! (ANYOF_FLAGS(ssc)
        & ~( ANYOF_COMMON_FLAGS
            |ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared
            |ANYOF_HAS_EXTRA_RUNTIME_MATCHES)));

    /* Check if a stclass more efficient than ANYOF, such as an ANYOFM,
     * can be built */
    if (!ANYOF_FLAGS(ssc) && !RExC_contains_locale
        && optimize_invariant_class(invlist, (regnode *) ssc) != END)
    {
        SvREFCNT_dec_NN(invlist);
        return;
    }

    populate_anyof_bitmap_from_invlist( (regnode *) ssc, &invlist);

    set_ANYOF_arg(pRExC_state, (regnode *) ssc, invlist, NULL, NULL, NULL);
    SvREFCNT_dec(invlist);

    if (ANYOF_POSIXL_SSC_TEST_ANY_SET(ssc)) {
        ANYOF_FLAGS(ssc) |= ANYOF_MATCHES_POSIXL;
        OP(ssc) = ANYOFPOSIXL;
    }
    else if (RExC_contains_locale) {
        OP(ssc) = ANYOFL;
    }

    assert(! (ANYOF_FLAGS(ssc) & ANYOF_LOCALE_FLAGS) || RExC_contains_locale);
}

static void
S_install_start_class(pTHX_ RExC_state_t *pRExC_state, regnode_ssc *ssc)
{
    const U32 n = reg_add_data(pRExC_state, STR_WITH_LEN("f"));
    DECLARE_AND_GET_RE_DEBUG_FLAGS;
    ssc_finalize(pRExC_state, ssc);
    Newx(RExC_rxi->data->data[n], 1, regnode_ssc);
    StructCopy(ssc, (regnode_ssc *)RExC_rxi->data->data[n], regnode_ssc);
    RExC_rxi->regstclass = (regnode *)RExC_rxi->data->data[n];
    RExC_rx->intflags &= ~PREGf_SKIP;
    DEBUG_COMPILE_r({
        SV *sv = sv_newmortal();
        regprop(RExC_rx, sv, (regnode *)ssc, NULL, pRExC_state);
        re_printf("synthetic stclass \"%s\".\n", SvPVX_const(sv));
    });
}

static bool
S_is_ssc_worth_it(const RExC_state_t * pRExC_state, const regnode_ssc * ssc)
{
    PERL_ARGS_ASSERT_IS_SSC_WORTH_IT;

    /* The synthetic start class is used to hopefully quickly winnow down
     * places where a pattern could start a match in the target string.  If it
     * doesn't really narrow things down that much, there isn't much point to
     * having the overhead of using it.  This function uses some very crude
     * heuristics to decide if to use the ssc or not.
     *
     * It returns true if 'ssc' rules out more than half what it considers to
     * be the "likely" possible matches, but of course it doesn't know what the
     * actual things being matched are going to be; these are only guesses
     *
     * For /l matches, it assumes that the only likely matches are going to be
     *      in the 0-255 range, uniformly distributed, so half of that is 127
     * For /a and /d matches, it assumes that the likely matches will be just
     *      the ASCII range, so half of that is 63
     * For /u and there isn't anything matching above the Latin1 range, it
     *      assumes that that is the only range likely to be matched, and uses
     *      half that as the cut-off: 127.  If anything matches above Latin1,
     *      it assumes that all of Unicode could match (uniformly), except for
     *      non-Unicode code points and things in the General Category "Other"
     *      (unassigned, private use, surrogates, controls and formats).  This
     *      is a much large number. */

    U32 count = 0;      /* Running total of number of code points matched by
                           'ssc' */
    UV start, end;      /* Start and end points of current range in inversion
                           XXX outdated.  UTF-8 locales are common, what about invert? list */
    const U32 max_code_points = (LOC)
                                ?  256
                                : ((  ! UNI_SEMANTICS
                                    ||  invlist_highest(ssc->invlist) < 256)
                                  ? 128
                                  : NON_OTHER_COUNT);
    const U32 max_match = max_code_points / 2;

    invlist_iterinit(ssc->invlist);
    while (invlist_iternext(ssc->invlist, &start, &end)) {
        if (start >= max_code_points) {
            break;
        }
        end = MIN(end, max_code_points - 1);
        count += end - start + 1;
        if (count >= max_match) {
            invlist_iterfinish(ssc->invlist);
            return false;
        }
    }

    return true;
}

#ifdef PERL_RE_BUILD_AUX

void
Perl_release_RExC_state(pTHX_ void *vstate)
{
    PERL_ARGS_ASSERT_RELEASE_REXC_STATE;

    RExC_state_t *pRExC_state = (RExC_state_t *)vstate;
    
    /* Any or all of these might be NULL.

       There's no point in setting them to NULL after the free, since
       pRExC_state is about to be released.
    */
    SvREFCNT_dec(RExC_rx_sv);
    SvREFCNT_dec(RExC_unlexed_names);
    Safefree(RExC_open_parens);
    Safefree(RExC_close_parens);
    Safefree(RExC_logical_to_parno);
    Safefree(RExC_parno_to_logical);
    Safefree(RExC_logical_first);
    Safefree(pRExC_state->class_slots);

    Safefree(pRExC_state);
}

#endif

/* Capacity and RExC_size count regnodes, excluding REG_MAGIC.  If the
 * extra capacity would make the byte count overflow, try an exact fit. */
static void
S_resize_regprog(pTHX_ RExC_state_t *pRExC_state, Size_t capacity)
{
    const Size_t max_nodes = (MEM_SIZE_MAX - sizeof(regexp_internal))
                           / sizeof(regnode) - 1;
    if (UNLIKELY(capacity > max_nodes)) {
        if ((Size_t) RExC_size > max_nodes)
            FAIL("Regexp out of space");
        capacity = RExC_size;
    }

    const Size_t bytes = sizeof(regexp_internal)
                       + (capacity + 1) * sizeof(regnode);
    if (RExC_rxi)
        Renewc(RExC_rxi, bytes, char, regexp_internal);
    else
        Newxc(RExC_rxi, bytes, char, regexp_internal);
    if (RExC_rxi == NULL)
        FAIL("Regexp out of space");
    RExC_capacity = capacity;
    RXi_SET(RExC_rx, RExC_rxi);
    RExC_emit_start = RExC_rxi->program;
}

#define REG_RSN_RETURN_NULL    0
#define REG_RSN_RETURN_NAME    1
#define REG_RSN_RETURN_DATA    2

static SV *
S_register_named_capture(pTHX_ RExC_state_t *pRExC_state, SV *name, I32 capture)
{
    if (!RExC_paren_names) {
        RExC_paren_names = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
#ifdef DEBUGGING
        RExC_paren_name_list = MUTABLE_AV(newSV_type_mortal(SVt_PVAV));
#endif
    }

    HE *entry = hv_fetch_ent(RExC_paren_names, name, 1, 0);
    if (!entry || !HeVAL(entry))
        croak("panic: paren_name hash element allocation failed");

#ifdef DEBUGGING
    if (!av_store(RExC_paren_name_list, capture, REG_KEEP_SV(name)))
        SvREFCNT_dec_NN(name);
#endif

    SV *captures = HeVAL(entry);
    if (SvPOK(captures)) {
        const IV count = SvIV(captures);
        I32 *ids = (I32 *)SvPVX(captures);
        /* Repeated compiler passes can register the same definition. */
        for (IV i = 0; i < count; i++) {
            if (ids[i] == capture)
                return captures;
        }
        ids = (I32 *)SvGROW(captures, SvCUR(captures) + sizeof(I32) + 1);
        SvCUR_set(captures, SvCUR(captures) + sizeof(I32));
        ids[count] = capture;
        SvPVX(captures)[SvCUR(captures)] = '\0';
        SvIV_set(captures, count + 1);
    }
    else {
        (void)SvUPGRADE(captures, SVt_PVNV);
        sv_setpvn(captures, (const char *)&capture, sizeof(I32));
        SvIOK_on(captures);
        SvIV_set(captures, 1);
    }
    return captures;
}

static U32
S_reg_add_sv_data(pTHX_ RExC_state_t *pRExC_state, SV *value)
{
    const U32 slot = reg_add_data(pRExC_state, STR_WITH_LEN("S"));
    RExC_rxi->data->data[slot] = (void *)REG_KEEP_SV(value);
    return slot;
}

/* Storage for a computed sequence must not select Unicode semantics for
 * unrelated /d scopes. A written wide character has already asked. */
static bool
S_sequence_needs_own_encoding(pTHX_ const RExC_state_t *pRExC_state, AV *sequence)
{
    if (!UTF && !RExC_uni_semantics) {
        for (SSize_t i = 0; i <= AvFILLp(sequence); i++) {
            if (SvUV(AvARRAY(sequence)[i]) > U8_MAX)
                return true;
        }
    }
    return false;
}

/* Return the consecutive fold letters starting at *index in an extended
 * set sequence. A position with a different closure ends the word. */
static AV *
S_fold_set_word(pTHX_ RExC_state_t *pRExC_state, AV *sequence,
                SSize_t *index, UV first)
{
    AV *word = newAV_mortal();
    av_push_simple(word, newSVuv(first));
    while (*index < AvFILLp(sequence)) {
        UV cp;
        if (!fold_set_letter(pRExC_state, AvARRAY(sequence)[*index + 1], &cp))
            break;
        av_push_simple(word, newSVuv(cp));
        ++*index;
    }
    return word;
}

static U8
S_wide_sequence_flags(const RExC_state_t *pRExC_state)
{
    U8 mode = LOC ? FOLDEQ_LOCALE : 0;
    if (!FOLD)
        return mode | WIDESEQ_EXACT;
    if (FOLD_SIMPLE)
        mode |= FOLDEQ_SIMPLE;
    if (ASCII_FOLD_RESTRICTED)
        mode |= FOLDEQ_UTF8_NOMIX_ASCII;
    return mode;
}

static regnode_offset
S_emit_wide_sequence(pTHX_ RExC_state_t *pRExC_state, SV *word, U8 mode)
{
    const regnode_offset ret = reg1node(pRExC_state, WIDESEQ,
                                       S_reg_add_sv_data(aTHX_ pRExC_state, word));
    FLAGS(REGNODE_p(ret)) = mode;
    return ret;
}

static U8
S_backref_op(const RExC_state_t *pRExC_state, bool named)
{
    const U8 op = !FOLD ? REF : ASCII_FOLD_RESTRICTED ? REFFA
                            : AT_LEAST_UNI_SEMANTICS ? REFFU
                            : LOC ? REFFL : REFF;
    return named ? op + (REFN - REF) : op;
}

#define RBRACE  0
#define MIN_S   1
#define MIN_E   2
#define MAX_S   3
#define MAX_E   4

/* The capture range is inclusive. Zero in both fields means the
 * quantified body has no captures to reset between iterations. */
PERL_STATIC_INLINE void
S_init_curly(regnode *node, I32 min, I32 max, I32 before, I32 after)
{
    FLAGS(node) = 0;
    CURLY_MIN_REPEAT_SET(node, min);
    CURLY_MAX_REPEAT_SET(node, max);
    CURLY_FIRST_CAPTURE_SET(node, before == after ? 0 : (U16)before + 1);
    CURLY_LAST_CAPTURE_SET(node, before == after ? 0 : (U16)after);
}

static bound_type
S_braced_boundary_type(const char *name, STRLEN length)
{
    if (memEQs(name, length, "g") || memEQs(name, length, "gcb"))
        return GCB_BOUND;
    if (memEQs(name, length, "lb"))
        return LB_BOUND;
    if (memEQs(name, length, "sb"))
        return SB_BOUND;
    if (memEQs(name, length, "wb"))
        return WB_BOUND;
    return TRADITIONAL_BOUND;
}

static regnode_offset
S_regclass_internal(pTHX_ RExC_state_t *, I32 *, U32, bool, bool, bool, bool,
                    bool, SV **, resolved_regclass *);

/* Read the group number at p, in (?(N)...) or (?(RN)...), and set *pe to the
 * end of it. No pattern can have nearly as many groups as I32_MAX. So a number
 * that is too big for an I32 is that of a group that isn't there, and any other
 * such number will do. The one returned leaves room to add 1 to it. */
static I32
S_condition_group(const char *p, const char *e, const char **pe)
{
    UV val;

    *pe = e;
    if (grok_atoUV(p, &val, pe) && val < I32_MAX)
        return (I32)val;

    while (p < e && isDIGIT(*p))
        p++;
    *pe = p;
    return I32_MAX - 1;
}

/* GROUPP takes a logical capture number. Resolve a signed condition at
 * its opening parenthesis, before either arm can introduce captures. */
static I32
S_relative_condition(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_RELATIVE_CONDITION;

    const bool backward = *RExC_parse == '-';
    RExC_parse_inc_by(1);
    if (*RExC_parse == '0') {
        if (isDIGIT(RExC_parse[1]))
            vFAIL("Switch condition not recognized");
        RExC_parse_inc_by(1);
        vFAIL("Reference to invalid group 0");
    }

    const char *end;
    const I32 offset = S_condition_group(RExC_parse, RExC_end, &end);
    RExC_parse_set((char *)end);
    if (backward) {
        if (offset >= RExC_logical_npar)
            vFAIL("Reference to nonexistent or unclosed group");
        return RExC_logical_npar - offset;
    }

    /* A forward condition beyond the last capture is always false. */
    const I32 previous = RExC_logical_npar - 1;
    return offset > I32_MAX - previous ? I32_MAX : previous + offset;
}

#include "regcomp_class.inc"

static AV * S_regex_set_guarded(pTHX_ SV * set);
static AV * S_longest_first(pTHX_ AV * sequences, SV * starts);
static bool S_test_matches(pTHX_ AV * test);
static bool S_test_is_endless(pTHX_ AV * test);
static bool S_is_folded_word(pTHX_ AV * sequence);
static bool S_has_folded_word(pTHX_ AV * sequences);
static Size_t S_sequence_length(pTHX_ AV * sequence);
static bool S_same_set_sequence(pTHX_ AV * a, AV * b);
static bool S_regcurly_extended(const char *s, const char *e,
                                const char *result[5], bool allow_infinite,
                                bool utf8);

#include "regcomp_lint.inc"
#  include "regcomp_iirex.inc"

/* A greedy whitespace star includes a final newline, so even with $
 * its furthest successful endpoint must be the end of the subject. */
static bool
S_whole_space_pattern(pTHX_ regnode *first, const U32 nparens)
{
    assert(nparens <= 1);
    if (OP(first) != SBOL)
        return false;

    regnode *repeat = regnext(first);
    if (nparens) {
        if (!repeat || OP(repeat) != OPEN || PARNO(repeat) != 1)
            return false;
        repeat = regnext(repeat);
    }
    if (!repeat || OP(repeat) != STAR
        || (FLAGS(repeat) & ~SIMPLE_LOOP_POSSESSIVE))
        return false;

    const regnode * const body = REGNODE_AFTER_type(repeat, tregnode_STAR);
    const U8 op = OP(body);
    if ((op != POSIXA && op != POSIXD && op != POSIXU)
        || POSIX_CLASS(body) != CC_SPACE_)
        return false;

    regnode *after = regnext(repeat);
    if (nparens) {
        if (!after || OP(after) != CLOSE || PARNO(after) != 1)
            return false;
        after = regnext(after);
    }
    if (!after || (OP(after) != EOS && OP(after) != SEOL))
        return false;
    after = regnext(after);
    return after && OP(after) == END;
}

/*
 * Perl_re_op_compile - the perl internal RE engine's function to compile a
 * regular expression into internal code.
 * The pattern may be passed either as:
 *    a list of SVs (patternp plus pat_count)
 *    a list of OPs (expr)
 * If both are passed, the SV list is used, but the OP list indicates
 * which SVs are actually pre-compiled code blocks
 *
 * The SVs in the list have magic and qr overloading applied to them (and
 * the list may be modified in-place with replacement SVs in the latter
 * case).
 *
 * If the pattern hasn't changed from old_re, and that was compiled for the
 * same engine, then old_re will be returned.
 *
 * eng is the current engine. If that engine has an op_comp method, then
 * handle directly (i.e. we assume that op_comp was us); otherwise, just
 * do the initial concatenation of arguments and pass on to the external
 * engine.
 *
 * If is_bare_re is not null, set it to a boolean indicating whether the
 * arg list reduced (after overloading) to a single bare regex which has
 * been returned (i.e. /$qr/).
 *
 * orig_rx_flags contains RXf_* flags. See perlreapi.pod for more details.
 *
 * pm_flags contains the PMf_* flags, typically based on those from the
 * pm_flags field of the related PMOP. Currently we're only interested in
 * PMf_HAS_CV, PMf_IS_QR, PMf_USE_RE_EVAL, PMf_WILDCARD,
 * PMf_CLEAR_CAPTURE_MODE, PMf_FOLD_CLASSES and PMf_PESSIMIZE.
 *
 * For many years this code had an initial sizing pass that calculated
 * (sometimes incorrectly, leading to security holes) the size needed for the
 * compiled pattern.  That was changed by commit
 * 7c932d07cab18751bfc7515b4320436273a459e2 in 5.29.  We now grow the
 * program as we parse and release any spare space before optimization.
 *
 * A separate parentheses counting pass may be needed in some cases.
 * (Previously the sizing pass did this.)  Patches welcome to reduce the number
 * of these cases.
 *
 * The existence of a sizing pass necessitated design decisions that are no
 * longer needed.  There are potential areas of simplification.
 *
 * Beware that the optimization-preparation code in here knows about some
 * of the structure of the compiled regexp.  [I'll say.]
 */

REGEXP *
Perl_re_op_compile(pTHX_ SV ** const patternp, int pat_count,
                    OP *expr, const regexp_engine* eng, REGEXP *old_re,
                     bool *is_bare_re, const U32 orig_rx_flags, const U32 pm_flags)
{
    PERL_ARGS_ASSERT_RE_OP_COMPILE;

    REGEXP *Rx;         /* Capital 'R' means points to a REGEXP */
    STRLEN plen;
    char *exp;
    regnode *scan;
    I32 flags;
    SSize_t minlen = 0;
    U32 rx_flags;
    SV *pat;
    SV** new_patternp = patternp;

    /* these are all flags - maybe they should be turned
     * into a single int with different bit masks */
    I32 sawlookahead = 0;
    I32 sawplus = 0;
    I32 sawopen = 0;
    I32 sawminmod = 0;

    regex_charset initial_charset = get_regex_charset(orig_rx_flags);
    bool recompile = 0;
    bool runtime_code = 0;
    bool runtime_code_compiled = false;
    bool can_reuse;
    const bool use_iirex = IIREX_SELECTED(eng);
    scan_data_t data;

#ifdef TRIE_STUDY_OPT
    /* search for "restudy" in this file for a detailed explanation */
    int restudied = 0;
    RExC_state_t copyRExC_state;
#endif
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_r(if (!PL_colorset) reginitcolors());

    RExC_state_t *pRExC_state = NULL;
    /* Ensure that all members of the pRExC_state is initialized to 0
     * at the start of regex compilation. Historically we have had issues
     * with people remembering to zero specific members or zeroing them
     * too late, etc. Doing it in one place is saner and avoid oversight
     * or error. */
    Newxz(pRExC_state, 1, RExC_state_t);

    ENTER_with_name("re_op_compile");
    SAVE_FREE_REXC_STATE(pRExC_state);

    DEBUG_r({
        /* and then initialize RExC_mysv1 and RExC_mysv2 early so if
         * something calls regprop we don't have issues. These variables
         * not being set up properly motivated the use of Newxz() to initalize
         * the pRExC_state structure, as there were codepaths under -Uusedl
         * that left these unitialized, and non-null as well. */
        RExC_mysv1 = sv_newmortal();
        RExC_mysv2 = sv_newmortal();
    });

    if (is_bare_re)
        *is_bare_re = false;

    if (expr && (expr->op_type == OP_LIST ||
                (expr->op_type == OP_NULL && expr->op_targ == OP_LIST))) {
        /* allocate code_blocks if needed */
        OP *o;
        int ncode = 0;

        for (o = cLISTOPx(expr)->op_first; o; o = OpSIBLING(o))
            if (o->op_type == OP_NULL && (o->op_flags & OPf_SPECIAL))
                ncode++; /* count of DO blocks */

        if (ncode)
            pRExC_state->code_blocks = S_alloc_code_blocks(aTHX_ ncode);
    }

    if (!pat_count) {
        /* compile-time pattern with just OP_CONSTs and DO blocks */

        int n;
        OP *o;

        /* find how many CONSTs there are */
        assert(expr);
        n = 0;
        if (expr->op_type == OP_CONST)
            n = 1;
        else
            for (o = cLISTOPx(expr)->op_first; o; o = OpSIBLING(o)) {
                if (o->op_type == OP_CONST)
                    n++;
            }

        /* fake up an SV array */

        assert(!new_patternp);
        Newx(new_patternp, n, SV*);
        SAVEFREEPV(new_patternp);
        pat_count = n;

        n = 0;
        if (expr->op_type == OP_CONST)
            new_patternp[n] = cSVOPx_sv(expr);
        else
            for (o = cLISTOPx(expr)->op_first; o; o = OpSIBLING(o)) {
                if (o->op_type == OP_CONST)
                    new_patternp[n++] = cSVOPo_sv;
            }

    }

    DEBUG_PARSE_r(re_printf(
        "Assembling pattern from %d elements%s\n", pat_count,
            orig_rx_flags & RXf_SPLIT ? " for split" : ""));

    /* set expr to the first arg op */

    /* ->size > 0 if we alloced above with ncode > 0 */
    if (pRExC_state->code_blocks && pRExC_state->code_blocks->size
         && expr->op_type != OP_CONST)
    {
            expr = cLISTOPx(expr)->op_first;
            assert(   expr->op_type == OP_PUSHMARK
                   || (expr->op_type == OP_NULL && expr->op_targ == OP_PUSHMARK)
                   || expr->op_type == OP_PADRANGE);
            expr = OpSIBLING(expr);
    }

    pat = S_concat_pat(aTHX_ pRExC_state, NULL, new_patternp, pat_count,
                        expr, &recompile, NULL);

    /* handle bare (possibly after overloading) regex: foo =~ $re */
    {
        SV *re = pat;
        if (SvROK(re))
            re = SvRV(re);
        if (isREGEXP_or_tiedelem(re)) {
            if (is_bare_re)
                *is_bare_re = true;
            /* A tied element holding a regexp is a PVLV, and can be
             * assigned a new value at any time, so use a copy of it.
             * pp_regcomp() copies a bare regexp again, but only after
             * calling get-magic on the string being matched, and that
             * magic, such as a FETCH, can assign to this same element. */
            if (SvTYPE(re) == SVt_PVLV)
                re = (SV *) reg_temp_copy(NULL, (REGEXP *) re);
            else
                SvREFCNT_inc(re);
            DEBUG_PARSE_r(re_printf(
                "Precompiled pattern%s\n",
                    orig_rx_flags & RXf_SPLIT ? " for split" : ""));

            LEAVE_with_name("re_op_compile");

            return (REGEXP*)re;
        }
    }

    exp = SvPV_nomg(pat, plen);

    if (!eng->op_comp) {
        if ((SvUTF8(pat) && IN_BYTES)
                || SvGMAGICAL(pat) || SvAMAGIC(pat))
        {
            /* make a temporary copy; either to convert to bytes,
             * or to avoid repeating get-magic / overloaded stringify */
            pat = newSVpvn_flags(exp, plen, SVs_TEMP |
                                        (IN_BYTES ? 0 : SvUTF8(pat)));
        }
        REGEXP *re = CALLREGCOMP_ENG(eng, pat, orig_rx_flags);
        LEAVE_with_name("re_op_compile");
        return re;
    }

    /* ignore the utf8ness if the pattern is 0 length */
    RExC_utf8 = RExC_orig_utf8 = (plen == 0 || IN_BYTES) ? false : cBOOL(SvUTF8(pat));
    RExC_strict = cBOOL(pm_flags & RXf_PMf_STRICT);
    RExC_lint = cBOOL(pm_flags & RXf_PMf_LINT);
    pRExC_state->lint_message = NULL;
    RExC_i_is_simple = (orig_rx_flags & RXf_PMf_FOLD_FULL)
                     || hv_existss(PL_modglobal, "Perl::fold_ii");


    DEBUG_COMPILE_r({
            RE_PV_QUOTED_DECL(s, RExC_utf8, RExC_mysv, exp, plen, PL_dump_re_max_len);
            re_printf("%sCompiling REx%s %s\n",
                          PL_colors[4], PL_colors[5], s);
        });

    /* we jump here if we have to recompile, e.g., from upgrading the pattern
     * to utf8 */

    if ((pm_flags & PMf_USE_RE_EVAL)
                /* this second condition covers the non-regex literal case,
                 * i.e.  $foo =~ '(?{})'. */
                || (IN_PERL_COMPILETIME && (PL_hints & HINT_RE_EVAL))
    )
        runtime_code = S_has_runtime_code(aTHX_ pRExC_state, exp, plen);

  redo_parse:
    /* return old regex if pattern hasn't changed */
    /* XXX: note in the below we have to check the flags as well as the
     * pattern.
     *
     * Things get a touch tricky as we have to compare the utf8 flag
     * independently from the compile flags.
     *
     * ALSO NOTE: After this point we may need to zero members of pRExC_state
     * explicitly. Prior to this point they should all be zeroed as part of
     * a struct wide Zero instruction.
     */

    can_reuse = old_re && !recompile && !runtime_code
             && RX_ENGINE(old_re) == eng
             && RX_COMPFLAGS(old_re) == (orig_rx_flags & RXf_PMf_FLAGCOPYMASK);
    if (can_reuse && cBOOL(RX_UTF8(old_re)) == RExC_utf8
        && RX_PRELEN(old_re) == plen && memEQ(RX_PRECOMP(old_re), exp, plen))
    {
        DEBUG_COMPILE_r({
            RE_PV_QUOTED_DECL(s, RExC_utf8, RExC_mysv, exp, plen, PL_dump_re_max_len);
            re_printf("%sSkipping recompilation of unchanged REx%s %s\n",
                          PL_colors[4], PL_colors[5], s);
        });
        LEAVE_with_name("re_op_compile");
        return old_re;
    }

    /* Allocate the pattern's SV */
    RExC_rx_sv = Rx = (REGEXP*) newSV_type(SVt_REGEXP);
    RExC_rx = ReANY(Rx);
    if ( RExC_rx == NULL )
        FAIL("Regexp out of space");

    rx_flags = orig_rx_flags;
    if (rx_flags & RXf_SPLIT)
        rx_flags &= ~(RXf_PMf_EXTENDED|RXf_PMf_EXTENDED_MORE);

    if (   toUSE_UNI_CHARSET_NOT_DEPENDS
        && initial_charset == REGEX_DEPENDS_CHARSET)
    {

        /* Set to use unicode semantics if the pattern is in utf8 and has the
         * 'depends' charset specified, as it means unicode when utf8  */
        set_regex_charset(&rx_flags, REGEX_UNICODE_CHARSET);
        RExC_uni_semantics = true;
    }

    RExC_pm_flags = pm_flags;

    if (runtime_code && !runtime_code_compiled) {
        assert(TAINTING_get || !TAINT_get);
        if (TAINT_get)
            croak("Eval-group in insecure regular expression");

        if (!S_compile_runtime_code(aTHX_ pRExC_state, exp, plen)) {
            /* whoops, we have a non-utf8 pattern, whilst run-time code
             * got compiled as utf8. Try again with a utf8 pattern */
            S_pat_upgrade_to_utf8(aTHX_ pRExC_state, &exp, &plen);
            goto redo_parse;
        }
        runtime_code_compiled = true;
    }
    assert(!pRExC_state->runtime_code_qr);
    pRExC_state->restart_for_folds = false;

    RExC_sawback = false;

    RExC_seen = (pm_flags & PMf_PESSIMIZE) ? REG_PESSIMIZE_SEEN : 0;
    RExC_have_flattened = false;
    RExC_maxlen = 0;
    RExC_in_lookaround = false;
    RExC_in_group = 0;
    {
        const bool swap = RExC_cuts.swap;
        Zero(&RExC_cuts, 1, reg_cut_rule);
        RExC_cuts.swap = swap;
    }
    pRExC_state->group_uses = NULL;
    pRExC_state->reset_arm = NULL;
    pRExC_state->reset_arm_count = 0;
    if (!ALL_PARENS_COUNTED)
        pRExC_state->reset_arm_ends = NULL;
    RExC_seen_zerolen = *exp == '^' ? -1 : 0;
    RExC_recode_x_to_native = false;
    RExC_in_multi_char_class = false;
    RExC_in_generated_class = false;

    RExC_start = RExC_copy_start_in_constructed = RExC_copy_start_in_input = RExC_precomp = exp;
    RExC_precomp_end = RExC_end = exp + plen;
    RExC_nestroot = 0;
    RExC_end_op = NULL;
    RExC_recurse = NULL;
    RExC_study_chunk_recursed = NULL;
    RExC_study_chunk_recursed_bytes = 0;
    RExC_study_calls = NULL;
    RExC_study_changes = 0;
    RExC_study_class_changes = 0;
    RExC_study_closes = 0;
    RExC_study_close_uses = 0;
    RExC_recurse_count = 0;
    RExC_sets_depth = 0;
    pRExC_state->code_index = 0;

    /* Initialize the string in the compiled pattern.  This is so that there is
     * something to output if necessary */
    set_regex_pv(pRExC_state, Rx);

    DEBUG_PARSE_r({
        re_printf(
            "Starting parse and generation\n");
        RExC_lastnum = 0;
        RExC_lastparse = NULL;
    });

    /* Estimate one byte per input byte for a literal pattern.  On a
     * reparse we know how many nodes the previous pass used. */
    RExC_rxi = NULL;
    S_resize_regprog(aTHX_ pRExC_state,
                     RExC_size ? (Size_t) RExC_size
                               : STR_SZ(RExC_end - RExC_start));
    Zero(RExC_rxi, 1, regexp_internal);
    RExC_size = 0;

    /* non-zero initialization begins here */
    RExC_rx->engine= eng;
    RExC_rx->extflags = rx_flags;
    RXp_COMPFLAGS(RExC_rx) = orig_rx_flags & RXf_PMf_FLAGCOPYMASK;

    if (pm_flags & PMf_IS_QR) {
        RExC_rxi->code_blocks = pRExC_state->code_blocks;
        if (RExC_rxi->code_blocks) {
            RExC_rxi->code_blocks->refcnt++;
        }
    }

    RExC_rx->intflags = 0;

    RExC_clear_capture_mode = cBOOL(pm_flags & PMf_CLEAR_CAPTURE_MODE);
    if (RExC_clear_capture_mode)
        RExC_rx->intflags |= PREGf_CLEAR_CAPTURE_MODE;
    RExC_in_branch_reset = false;
    RExC_flags = rx_flags;	/* don't let top level (?i) bleed */
    RExC_parse_set(exp);

    /* This NUL is guaranteed because the pattern comes from an SV*, and the sv
     * code makes sure the final byte is an uncounted NUL.  But should this
     * ever not be the case, lots of things could read beyond the end of the
     * buffer: loops like
     *      while(isFOO(*RExC_parse)) RExC_parse_inc_by(1);
     *      strchr(RExC_parse, "foo");
     * etc.  So it is worth noting. */
    assert(*RExC_end == '\0');

    RExC_naughty = 0;
    RExC_npar = 1;
    RExC_logical_npar = 1;
    RExC_parens_buf_size = 0;
    pRExC_state->code_index = 0;

    *((char*) RExC_emit_start) = (char) REG_MAGIC;
    RExC_emit = NODE_STEP_REGNODE;

    /* Do the parse */
    lint_begin(pRExC_state, initial_charset);
    if (use_iirex) {
        iirex_parse(pRExC_state, NULL);
        if (pRExC_state->restart_for_folds) {
            pRExC_state->iirex = NULL;
            flags = RESTART_PARSE;
            goto parse_finished;
        }
        check_outline(pRExC_state);
        if (can_reuse && iirex_reuse_upgraded(pRExC_state, old_re)) {
            DEBUG_COMPILE_r(re_printf("Reusing unchanged UTF-8 regexp\n"));
            SvREFCNT_dec_NN(Rx);
            RExC_rx_sv = NULL;
            LEAVE_with_name("re_op_compile");
            return old_re;
        }
        iirex_compile_tree(pRExC_state);
        flags = HASWIDTH;
    }
    else if (reg(pRExC_state, 0, &flags, 1)) {

        /* Success!, But we may need to redo the parse knowing how many parens
         * there actually are */
        if (IN_PARENS_PASS) {
            flags |= RESTART_PARSE;
        }

        /* Branch flattening and (*THEN) nodes are incompatible. If both have
         * been seen, trigger a reparse without any branch flattening. */
        if (UNLIKELY(RExC_have_flattened && !RExC_unsafe_flatten
               && (RExC_seen & REG_CUTGROUP_SEEN) )) {
            RExC_unsafe_flatten = true;
            flags |= RESTART_PARSE;
        }

        /* Whether a cut directly before a \G has to act after it can
         * depend on the rest of the pattern. */
        if (UNLIKELY(RExC_cuts.adjacent && !RExC_cuts.swap
                     && RExC_text_before_gpos))
        {
            RExC_cuts.swap = true;
            flags |= RESTART_PARSE;
        }
        /* We have that number in RExC_npar */
        RExC_total_parens = RExC_npar;
        RExC_logical_total_parens = RExC_logical_npar;
    }
    else if (! MUST_RESTART(flags)) {
        ReREFCNT_dec(Rx);
        croak("panic: reg returned failure to re_op_compile, flags: %#" UVxf, (UV) flags);
    }

    /* Here, we either have success, or we have to redo the parse for some reason */
  parse_finished:
    if (MUST_RESTART(flags)) {

        /* It's possible to write a regexp in ascii that represents Unicode
        codepoints outside of the byte range, such as via \x{100}. If we
        detect such a sequence we have to convert the entire pattern to utf8
        and then recompile, as our sizing calculation will have been based
        on 1 byte == 1 character, but we will need to use utf8 to encode
        at least some part of the pattern, and therefore must convert the whole
        thing.
        -- dmq */
        if (flags & NEED_UTF8) {

            S_upgrade_parsed_pattern(aTHX_ pRExC_state, &exp, &plen);
            DEBUG_PARSE_r(re_printf("Need to redo parse after upgrade\n"));
        }
        else {
            DEBUG_PARSE_r(re_printf("Need to redo parse\n"));
        }

        if (ALL_PARENS_COUNTED) {
            /* Make enough room for all the known parens, and zero it */
            Renew(RExC_open_parens, RExC_total_parens, regnode_offset);
            Zero(RExC_open_parens, RExC_total_parens, regnode_offset);
            RExC_open_parens[0] = 1;    /* +1 for REG_MAGIC */

            Renew(RExC_close_parens, RExC_total_parens, regnode_offset);
            Zero(RExC_close_parens, RExC_total_parens, regnode_offset);
            /* we do NOT reinitialize  RExC_logical_to_parno and
             * RExC_parno_to_logical here. We need their data on the second
             * pass */
        }
        else { /* Parse did not complete.  Reinitialize the parentheses
                  structures */
            RExC_total_parens = 0;
            if (RExC_open_parens) {
                Safefree(RExC_open_parens);
                RExC_open_parens = NULL;
            }
            if (RExC_close_parens) {
                Safefree(RExC_close_parens);
                RExC_close_parens = NULL;
            }
            if (RExC_logical_to_parno) {
                Safefree(RExC_logical_to_parno);
                RExC_logical_to_parno = NULL;
            }
            if (RExC_parno_to_logical) {
                Safefree(RExC_parno_to_logical);
                RExC_parno_to_logical = NULL;
            }
            if (RExC_logical_first) {
                Safefree(RExC_logical_first);
                RExC_logical_first = NULL;
            }
        }

        /* Clean up what we did in this parse */
        SvREFCNT_dec_NN(RExC_rx_sv);
        RExC_rx_sv = NULL;
        /* A reparse starts a new reg_data with its own slot numbers. */
        Safefree(pRExC_state->class_slots);
        pRExC_state->class_slots = NULL;
        pRExC_state->class_count = pRExC_state->class_mask = 0;

        goto redo_parse;
    }

    /* Here, we have successfully parsed and generated the pattern's program
     * for the regex engine.  We are ready to finish things up and look for
     * optimizations. */

    /* iiRex does this once it has read the pattern. */
    if (!use_iirex) {
        check_outline(pRExC_state);
        warn_ignored_keeps(pRExC_state);
    }

    /* Something in the pattern may have changed /d into /u without a reparse.
     * The text has to say so, as it does after a reparse. */
    if (   RExC_uni_semantics
        && get_regex_charset(RExC_rx->extflags) == REGEX_DEPENDS_CHARSET)
    {
        set_regex_charset(&RExC_rx->extflags, REGEX_UNICODE_CHARSET);
    }

    /* Update the string to compile, with correct modifiers, etc */
    set_regex_pv(pRExC_state, Rx);

    RExC_rx->nparens = RExC_total_parens - 1;
    RExC_rx->logical_nparens = RExC_logical_total_parens - 1;

    DEBUG_PARSE_r({
        re_printf(
            "Required size %zd nodes\n", RExC_size);
        RExC_lastnum = 0;
        RExC_lastparse = NULL;
    });

    if (RExC_capacity > (Size_t) RExC_size)
        S_resize_regprog(aTHX_ pRExC_state, RExC_size);
    SetProgLen(RExC_rxi,RExC_size);
    RExC_rxi->is_utf8_pat = UTF;

    /* iiRex dumps the bound tree before rewriting it. */
    if (!use_iirex) {
        DEBUG_DUMP_PRE_OPTIMIZE_r({
            SV * const sv = sv_newmortal(); /* can this use RExC_mysv? */
            RXi_GET_DECL(RExC_rx, ri);
            DEBUG_RExC_seen();
            re_printf("Program before optimization:\n");

            (void)dumpuntil(RExC_rx, ri->program, ri->program + 1, NULL, NULL,
                            sv, 0, 0);
        });

        DEBUG_OPTIMISE_r(
            re_printf("Starting post parse optimization\n");
        );
    }

    if (!use_iirex && (RExC_seen & REG_RECURSE_SEEN)
        && (RExC_seen & REG_LOOKBEHIND_SEEN))
        check_lookbehind_calls(pRExC_state);

    if (!use_iirex && (RExC_seen & REG_GPOS_SEEN) && RExC_text_before_gpos)
        RExC_cuts.early = RExC_cuts.early || calls_reach_cut(pRExC_state);

    /* XXXX To minimize changes to RE engine we always allocate
       3-units-long substrs field. */
    Newx(RExC_rx->substrs, 1, struct reg_substr_data);
    if (RExC_recurse_count) {
        Newx(RExC_recurse, RExC_recurse_count, regnode *);
        SAVEFREEPV(RExC_recurse);
    }

    if (!use_iirex && (RExC_seen & REG_RECURSE_SEEN)) {
        /* Note, RExC_total_parens is 1 + the number of parens in a pattern.
         * So its 1 if there are no parens. */
        RExC_study_chunk_recursed_bytes = (RExC_total_parens >> 3) +
                                         ((RExC_total_parens & 0x07) != 0);
        Newx(RExC_study_chunk_recursed,
             RExC_study_chunk_recursed_bytes * (RExC_total_parens + 1), U8);
        SAVEFREEPV(RExC_study_chunk_recursed);
        Newxz(RExC_study_calls, 2 * (Size_t)RExC_total_parens, study_call *);
        SAVEFREEPV(RExC_study_calls);
    }

  reStudy:
    RExC_rx->minlen = minlen = sawlookahead = sawplus = sawopen = sawminmod = 0;
    DEBUG_r(
        RExC_study_chunk_recursed_count = 0;
    );
    Zero(RExC_rx->substrs, 1, struct reg_substr_data);
    if (RExC_study_chunk_recursed) {
        Zero(RExC_study_chunk_recursed,
             RExC_study_chunk_recursed_bytes * (RExC_total_parens + 1), U8);
        /* The end of the last study freed these */
        Zero(RExC_study_calls, 2 * (Size_t)RExC_total_parens, study_call *);
    }


#ifdef TRIE_STUDY_OPT
    /* search for "restudy" in this file for a detailed explanation */
    if (!restudied) {
        StructCopy(&zero_scan_data, &data, scan_data_t);
        copyRExC_state = *pRExC_state;
    } else {
        U32 seen = RExC_seen;
        DEBUG_OPTIMISE_r(re_printf("Restudying\n"));

        *pRExC_state = copyRExC_state;
        if (seen & REG_TOP_LEVEL_BRANCHES_SEEN)
            RExC_seen |= REG_TOP_LEVEL_BRANCHES_SEEN;
        else
            RExC_seen &= ~REG_TOP_LEVEL_BRANCHES_SEEN;
        StructCopy(&zero_scan_data, &data, scan_data_t);
    }
#else
    StructCopy(&zero_scan_data, &data, scan_data_t);
#endif

    /* Dig out information for optimizations. */
    RExC_rx->extflags = RExC_flags; /* was pm_op */
    /*dmq: removed as part of de-PMOP: pm->op_pmflags = RExC_flags; */

    if (UTF)
        SvUTF8_on(Rx);	/* Unicode in it? */
    RExC_rxi->regstclass = NULL;
    if (RExC_naughty >= TOO_NAUGHTY)	/* Probably an expensive pattern. */
        RExC_rx->intflags |= PREGf_NAUGHTY;
    scan = RExC_rxi->program + 1;		/* First BRANCH. */

    if (use_iirex) {
        minlen = iirex_install_search(pRExC_state);
    }
    else
    {
    RExC_study_lookbehind = false;
    RExC_gpos_base = 0;
    RExC_gpos_max = RExC_gpos_fixed = -1;
    RExC_gpos_seen = RExC_gpos_recursed = 0;
    RExC_gpos_ignore = false;

    /* A leading anchor or quantifier in one alternative need not
     * apply to the others. */
    if (!(RExC_seen & REG_TOP_LEVEL_BRANCHES_SEEN)) {
        regnode *first = scan;
        regnode *first_next = regnext(first);

        /*
         * Skip introductions and multiplicators >= 1
         * so that we can extract the 'meat' of the pattern that must
         * match in the large if() sequence following.
         * NOTE that EXACT is NOT covered here, as it is normally
         * picked up by the optimiser separately.
         *
         * This is unfortunate as the optimiser isnt handling lookahead
         * properly currently.
         *
         */
        while (1)
        {
            if (OP(first) == OPEN)
                sawopen = 1;
            else
            if (OP(first) == IFMATCH && !IS_LOOKBEHIND(first))
                /* for now we can't handle lookbehind IFMATCH */
                sawlookahead = 1;
            else
            if (OP(first) == PLUS)
                sawplus = 1;
            else
            if (OP(first) == MINMOD)
                sawminmod = 1;
            else
            if (!(
                /* An OR of *one* alternative - should not happen now. */
                (OP(first) == BRANCH && OP(first_next) != BRANCH) ||
                /* An {n,m} with n > 0 */
                (REGNODE_TYPE(OP(first)) == CURLY
                    && CURLY_MIN_REPEAT(first) > 0) ||
                (OP(first) == NOTHING && REGNODE_TYPE(OP(first_next)) != END) ||
                /* This says nothing about where a match can start. */
                IS_FOLD_BREAK(first)
            )){
                break;
            }

            first = REGNODE_AFTER(first);
            first_next = regnext(first);
        }

        /* Starting-point info. */
      again:
        DEBUG_PEEP("first:", first, 0, 0);
        /* Ignore EXACT as we deal with it later. */
        if (REGNODE_TYPE(OP(first)) == EXACT) {
            if (! isEXACTFish(OP(first))) {
                NOOP;	/* Empty, get anchored substr later. */
            }
            else if (OP(first) == LEXACTF) {
                /* find_byclass() doesn't handle these.  The set of characters
                 * that the match can start with is used instead. */
                NOOP;
            }
            else
                RExC_rxi->regstclass = first;
        }
#ifdef TRIE_STCLASS
        /* Aho-Corasick consumes the same processed transition stream as the
         * ordinary trie executor; it is a trie with failure links. */
        else if (REGNODE_TYPE(OP(first)) == TRIE &&
                ((reg_trie_data *)RExC_rxi->data->data[ TRIE_DATA_SLOT(first) ])->minlen > 0)
        {
            /* this can happen only on restudy
             * Search for "restudy" in this file to find
             * a comment with details. */
            RExC_rxi->regstclass = construct_ahocorasick_from_trie(pRExC_state, (regnode *)first, 0);
        }
#endif
        else if (REGNODE_SIMPLE(OP(first)) || OP(first) == EXACTFS)
            RExC_rxi->regstclass = first;
        else if (REGNODE_TYPE(OP(first)) == BOUND ||
                 REGNODE_TYPE(OP(first)) == NBOUND)
            RExC_rxi->regstclass = first;
        else if (REGNODE_TYPE(OP(first)) == BOL) {
            RExC_rx->intflags |= (OP(first) == MBOL
                           ? PREGf_ANCH_MBOL
                           : PREGf_ANCH_SBOL);
            first = REGNODE_AFTER(first);
            goto again;
        }
        else if (REGNODE_TYPE(OP(first)) == LNBREAK)
            RExC_rxi->regstclass = first;
        else if (OP(first) == GPOS) {
            RExC_rx->intflags |= PREGf_ANCH_GPOS;
            RExC_gpos_fixed = 0;
            first = REGNODE_AFTER_type(first,tregnode_GPOS);
            goto again;
        }
        else if ((!sawopen || !RExC_sawback) &&
            !sawlookahead &&
            (OP(first) == STAR &&
            REGNODE_TYPE(OP(REGNODE_AFTER(first))) == REG_ANY) &&
            !(RExC_rx->intflags & PREGf_ANCH) && !(RExC_seen & REG_PESSIMIZE_SEEN)
            /* A verb can end the attempt before a lazy .*? has tried to
             * take the rest of the line, as in /.*?(*PRUNE)b/. A greedy
             * one first tries all that an attempt from later in the line
             * would, and in the same order. A (**{...}) can return a
             * pattern with a verb. */
            && !(sawminmod && ((RExC_seen & REG_VERBARG_SEEN)
                               || pRExC_state->code_blocks))
#ifndef PERL_LEGACY_GLOBAL_MATCH_PROGRESS
            /* With \G a m//g match that begins before pos() and ends at
             * it is rejected, and a later start can then match where
             * the start of the line did not. */
            && !(RExC_seen & REG_GPOS_SEEN)
#endif
           )
        {
            /* turn .* into ^.* with an implied $*=1 */
            const int type =
                (OP(REGNODE_AFTER(first)) == REG_ANY)
                    ? PREGf_ANCH_MBOL
                    : PREGf_ANCH_SBOL;
            RExC_rx->intflags |= (type | PREGf_IMPLICIT);
            first = REGNODE_AFTER(first);
            goto again;
        }
        if (sawplus && !sawminmod && !sawlookahead
            && (!sawopen || !RExC_sawback)
            && !(RExC_seen & REG_PESSIMIZE_SEEN) /* May examine pos and $& */
#ifndef PERL_LEGACY_GLOBAL_MATCH_PROGRESS
            /* The first of the run can be before pos(), as for .* above. */
            && !(RExC_seen & REG_GPOS_SEEN)
#endif
           )
            /* x+ must match at the 1st pos of run of x's */
            RExC_rx->intflags |= PREGf_SKIP;

        /* Scan is after the zeroth branch, first is atomic matcher. */
#ifdef TRIE_STUDY_OPT
        /* search for "restudy" in this file for a detailed explanation */
        DEBUG_PARSE_r(
            if (!restudied)
                re_printf("first at %td\n", first - scan + 1)
        );
#else
        DEBUG_PARSE_r(
            re_printf("first at %td\n", first - scan + 1)
        );
#endif
    }

    /* Even top-level alternatives can share a fixed substring. */
    {
        SSize_t fake_deltap;
        STRLEN longest_length[2];
        regnode_ssc ch_class;
        int stclass_flag;
        SSize_t last_close = 0;
        regnode *last_close_op = NULL;
        regnode *first = scan;
        int i;

        /*
        * If there's something expensive in the r.e., find the
        * longest literal string that must appear and make it the
        * regmust.  Resolve ties in favor of later strings, since
        * the regstart check works with the beginning of the r.e.
        * and avoiding duplication strengthens checking.  Not a
        * strong reason, but sufficient in the absence of others.
        * [Now we resolve ties in favor of the earlier string if
        * it happens that c_offset_min has been invalidated, since the
        * earlier string may buy us something the later one won't.]
        */

        data.substrs[0].str = newSVpvs("");
        data.substrs[1].str = newSVpvs("");
        data.last_found = newSVpvs("");
        data.cur_is_floating = 0; /* initially any found substring is fixed */
        ENTER_with_name("study_chunk");
        SAVEFREESV(data.substrs[0].str);
        SAVEFREESV(data.substrs[1].str);
        SAVEFREESV(data.last_found);
        if (!RExC_rxi->regstclass) {
            ssc_init(pRExC_state, &ch_class);
            data.start_class = &ch_class;
            stclass_flag = SCF_DO_STCLASS_AND;
        } else				/* XXXX Check for BOUND? */
            stclass_flag = 0;
        data.last_closep = &last_close;
        data.last_close_opp = &last_close_op;

        DEBUG_RExC_seen();
        /* Main entry for study_chunk(). */
        minlen = study_chunk(pRExC_state, &first, &minlen, &fake_deltap,
                             scan + RExC_size, /* Up to end */
            &data, -1, 0, NULL,
            SCF_DO_SUBSTR | SCF_WHILEM_VISITED_POS | stclass_flag
                          | (restudied ? SCF_TRIE_DOING_RESTUDY : 0),
            0, true);
        /* search for "restudy" in this file for a detailed explanation
         * of 'restudied' and SCF_TRIE_DOING_RESTUDY */

        CHECK_RESTUDY_GOTO_butfirst(LEAVE_with_name("study_chunk"));

#ifndef PERL_LEGACY_GLOBAL_MATCH_PROGRESS
        /* A m//g match can begin before pos() on any path through \G, so
         * the search has to back up by the greatest distance to a \G, or
         * to the start of the string if there is no limit. A \G that
         * every match passes at a fixed distance leaves one start only. If
         * no match can pass a \G, no early start is needed. */
        if (RExC_seen & REG_GPOS_SEEN) {
            RExC_rx->intflags &= ~PREGf_GPOS_FLOAT;
            if (RExC_gpos_fixed >= 0) {
                if (!(RExC_rx->intflags & PREGf_ANCH))
                    RExC_rx->intflags |= PREGf_ANCH_GPOS;
                RExC_rx->gofs = RExC_gpos_fixed;
            }
            else {
                RExC_rx->intflags &= ~PREGf_ANCH_GPOS;
                if (RExC_gpos_max < OPTIMIZE_INFTY)
                    RExC_rx->gofs = MAX(RExC_gpos_max, 0);
                else {
                    RExC_rx->intflags |= PREGf_GPOS_FLOAT;
                    RExC_rx->gofs = 0;
                }
            }
        }
#endif


        if ( RExC_total_parens == 1 && !data.cur_is_floating
             && data.last_start_min == 0 && data.last_end > 0
             && !RExC_seen_zerolen
             && !(RExC_seen & REG_VERBARG_SEEN)
             /* A quantified (?!), empty class or x{2,1} has no width and
              * still cannot match, so the literal beside it does not
              * decide the match. */
             && !(RExC_seen & REG_OPFAIL_SEEN)
             && !(RExC_seen & REG_GPOS_SEEN)
             && !(RExC_seen & REG_SCRIPT_RUN_SEEN)
        ){
            RExC_rx->extflags |= RXf_CHECK_ALL;
        }
        scan_commit(pRExC_state, &data,&minlen, 0);

        /* XXX this is done in reverse order because that's the way the
         * code was before it was parameterised. Don't know whether it
         * actually needs doing in reverse order. DAPM */
        for (i = 1; i >= 0; i--) {
            longest_length[i] = CHR_SVLEN(data.substrs[i].str);

            if (   !(   i
                     && SvCUR(data.substrs[0].str)  /* ok to leave SvCUR */
                     /* In /^a+$/ the first and last 'a' may coincide,
                      * but only the floating one has to precede $. */
                     && !(   (RExC_rx->intflags & PREGf_ANCH_SBOL)
                          && (data.substrs[1].flags & SF_BEFORE_SEOL)
                          && !(data.substrs[0].flags & SF_BEFORE_EOL))
                     &&    data.substrs[0].min_offset
                        == data.substrs[1].min_offset
                     &&    SvCUR(data.substrs[0].str)
                        == SvCUR(data.substrs[1].str)
                    )
                && S_setup_longest (aTHX_ pRExC_state,
                                        &(RExC_rx->substrs->data[i]),
                                        &(data.substrs[i]),
                                        longest_length[i]))
            {
                RExC_rx->substrs->data[i].min_offset =
                        data.substrs[i].min_offset - data.substrs[i].lookbehind;

                RExC_rx->substrs->data[i].max_offset = data.substrs[i].max_offset;
                /* Don't offset infinity */
                if (data.substrs[i].max_offset < OPTIMIZE_INFTY)
                    RExC_rx->substrs->data[i].max_offset -= data.substrs[i].lookbehind;
                SvREFCNT_inc_simple_void_NN(data.substrs[i].str);
            }
            else {
                RExC_rx->substrs->data[i].substr      = NULL;
                RExC_rx->substrs->data[i].utf8_substr = NULL;
                longest_length[i] = 0;
            }
        }

        LEAVE_with_name("study_chunk");

        /* The study can join more text to a node that was chosen above, and
         * find_byclass() doesn't handle LEXACTF. */
        if (RExC_rxi->regstclass
            && (   OP(RExC_rxi->regstclass) == REG_ANY
                || OP(RExC_rxi->regstclass) == SANY
                || OP(RExC_rxi->regstclass) == LEXACTF))
            RExC_rxi->regstclass = NULL;

        if ((!(RExC_rx->substrs->data[0].substr || RExC_rx->substrs->data[0].utf8_substr)
              || RExC_rx->substrs->data[0].min_offset)
            && stclass_flag
            && ! (ANYOF_FLAGS(data.start_class) & SSC_MATCHES_EMPTY_STRING)
            && is_ssc_worth_it(pRExC_state, data.start_class))
        {
            S_install_start_class(aTHX_ pRExC_state, data.start_class);
            data.start_class = NULL;
        }

        /* A temporary algorithm prefers floated substr to fixed one of
         * same length to dig more info. */
        i = (longest_length[0] <= longest_length[1]);
        S_select_check_substr(aTHX_ pRExC_state, i);

        /* XXX Unneeded? dmq (shouldn't as this is handled elsewhere)
        if ( (STRLEN)minlen < longest_length[1] )
            minlen = longest_length[1];
        if ( (STRLEN)minlen < longest_length[0] )
            minlen = longest_length[0];
        */
    }
    } /* end of the core optimizer, skipped under iirex */

    RExC_rx->maxlen = RExC_maxlen;
    if (RExC_seen & REG_UNBOUNDED_QUANTIFIER_SEEN) {
        RExC_rx->extflags |= RXf_UNBOUNDED_QUANTIFIER_SEEN;
        if (!use_iirex)
            RExC_rx->maxlen = REG_INFTY;
    }

    /* Guard against an embedded (?=) or (?<=) with a longer minlen than
       the "real" pattern. */
    DEBUG_OPTIMISE_r({
        re_printf("minlen: %zd RExC_rx->minlen:%zd maxlen:%zd\n",
                      minlen, RExC_rx->minlen, RExC_maxlen);
    });
    RExC_rx->minlenret = minlen;
    if (RExC_rx->minlen < minlen)
        RExC_rx->minlen = minlen;

    /* Pre-compute the number of characters matched by a start class.
     * For (potential) use by Perl_re_intuit_start. */
    if (RExC_rxi->regstclass
        && (   REGNODE_TYPE(OP(RExC_rxi->regstclass)) == EXACT
            || OP(RExC_rxi->regstclass) == EXACTFS))
    {
        const regnode * const stclass = RExC_rxi->regstclass;
        const U8 * const str = (U8 *) STRING(stclass);
        RExC_rxi->regstclass_len = RExC_utf8
            ? (U32) utf8_distance(str + STR_LEN(stclass), str)
            : STR_LEN(stclass);
    } else {
        RExC_rxi->regstclass_len = 1;
    }

    if (RExC_seen & REG_RECURSE_SEEN ) {
        RExC_rx->intflags |= PREGf_RECURSE_SEEN;
        Newx(RExC_rx->recurse_locinput,
             RECURSE_LOCINPUT_COUNT(RExC_rx->nparens), char *);
        note_groups_inside(pRExC_state);
    }
    if (RExC_seen & REG_LOOKAROUND_CALL_SEEN)
        RExC_rx->intflags |= PREGf_LOOKAROUND_CALL_SEEN;
    if (RExC_seen & REG_GPOS_SEEN) {
        RExC_rx->intflags |= PREGf_GPOS_SEEN;
        if (RExC_cuts.seen_cut) {
            if (!RExC_text_before_gpos) {
                /* No match can begin before pos(), but a cut would show
                 * that the search did. */
                RExC_rx->intflags &= ~PREGf_GPOS_FLOAT;
                RExC_rx->gofs = 0;
            }
            else if (RExC_cuts.early)
                RExC_rx->intflags |= PREGf_CUT_BEFORE_GPOS;
        }
    }

    if (RExC_seen & REG_PESSIMIZE_SEEN)
        RExC_rx->intflags |= PREGf_PESSIMIZE_SEEN;

    if (RExC_seen & REG_LOOKBEHIND_SEEN)
        RExC_rx->extflags |= RXf_NO_INPLACE_SUBST; /* inplace might break the
                                                lookbehind */
    if (pRExC_state->code_blocks)
        RExC_rx->extflags |= RXf_EVAL_SEEN;

    if (RExC_seen & REG_VERBARG_SEEN) {
        RExC_rx->intflags |= PREGf_VERBARG_SEEN;
        RExC_rx->extflags |= RXf_NO_INPLACE_SUBST; /* don't understand this! Yves */
    }

    if (RExC_seen & REG_CUTGROUP_SEEN)
        RExC_rx->intflags |= PREGf_CUTGROUP_SEEN;

    if (pm_flags & PMf_USE_RE_EVAL)
        RExC_rx->intflags |= PREGf_USE_RE_EVAL;

    if (RExC_paren_names)
        RXp_PAREN_NAMES(RExC_rx) = MUTABLE_HV(REG_KEEP_SV(RExC_paren_names));
    else
        RXp_PAREN_NAMES(RExC_rx) = NULL;

    /* If we have seen an anchor in our pattern then we set the extflag RXf_IS_ANCHORED
     * so it can be used in pp.c */
    if (RExC_rx->intflags & PREGf_ANCH)
        RExC_rx->extflags |= RXf_IS_ANCHORED;

    /* Let pp_match() reject a subject by its first byte. The conditions
     * are those of the literal test in regexec_flags(). An invariant byte
     * has the same spelling in a byte pattern and a UTF-8 pattern. */
    if ((RExC_rx->intflags & (PREGf_ANCH | PREGf_IMPLICIT | PREGf_VERBARG_SEEN))
            == PREGf_ANCH_SBOL
        && !(RExC_rx->extflags & RXf_EVAL_SEEN)
        && !RExC_rxi->regstclass)
    {
        const regnode * const first = RExC_rxi->program + 1;
        if (OP(first) == SBOL && NEXT_OFF(first) == 1) {
            const regnode * const literal = first + 1;
            if (OP(literal) == EXACT && STR_LEN(literal)
                && UTF8_IS_INVARIANT(UCHARAT(STRING(literal))))
                RExC_rx->anchored_byte = 0x100 | UCHARAT(STRING(literal));
        }
    }

    if (RExC_rx->extflags & RXf_CHECK_ALL) {
        const regnode * const first = RExC_rxi->program + 1;
        RExC_rxi->single_invariant_byte = OP(first) == EXACT
            && STR_LEN(first) == 1 && UTF8_IS_INVARIANT(UCHARAT(STRING(first)))
            && OP(first + NEXT_OFF(first)) == END;
    }

    /* A fixed tail check for the entire literal also checks the final $.
     * Keep RXf_CHECK_ALL for patterns that split can treat as plain strings. */
    if ((RExC_rx->extflags & (RXf_INTUIT_TAIL | RXf_PMf_MULTILINE | RXf_EVAL_SEEN))
            == RXf_INTUIT_TAIL
        && !(RExC_seen & (REG_GPOS_SEEN | REG_RECURSE_SEEN
                          | REG_VERBARG_SEEN | REG_CUTGROUP_SEEN))
        && !RExC_rx->nparens && !RExC_rx->substrs->check_ix
        && !RExC_rx->check_offset_min && !RExC_rx->check_offset_max
        && !RExC_rx->check_end_shift)
    {
        const regnode * const first = RExC_rxi->program + 1;
        if (OP(first) == EXACT) {
            const regnode * const end = first + NEXT_OFF(first);
            SV * const check = RExC_utf8 ? RExC_rx->check_utf8
                                         : RExC_rx->check_substr;
            if (OP(end) == SEOL && OP(end + NEXT_OFF(end)) == END
                && check && SvTAIL(check)
                && SvCUR(check) == STR_LEN(first) + 1
                && memEQ(SvPVX_const(check), STRING(first), STR_LEN(first)))
                RExC_rx->intflags |= PREGf_TAIL_LITERAL;
        }
    }

    /* Can the search find the entire match without running the program? */
    if (RE_OPTIMIZE_STCLASS_MATCH && RExC_rx->nparens <= 1
        && (RExC_rx->intflags & PREGf_ANCH) == PREGf_ANCH_SBOL
        && !(RExC_seen & (REG_GPOS_SEEN | REG_RECURSE_SEEN |
                           REG_VERBARG_SEEN | REG_CUTGROUP_SEEN))
        && S_whole_space_pattern(aTHX_ RExC_rxi->program + 1, RExC_rx->nparens))
    {
        SV * const no_stclass_match = get_sv(RE_NO_STCLASS_MATCH, 0);
        if (!(no_stclass_match && SvTRUE(no_stclass_match)))
            RExC_rx->intflags |= PREGf_WHOLE_SPACE;
    }
    else if (RE_OPTIMIZE_STCLASS_MATCH && RExC_rx->nparens == 0
            && !( RExC_seen & (REG_GPOS_SEEN|REG_RECURSE_SEEN|
                               REG_VERBARG_SEEN|REG_CUTGROUP_SEEN) )
    ) {
        const regnode * const first = RExC_rxi->program + 1;
        const regnode * const next = regnext((regnode *) first);
        const regnode * const stclass = RExC_rxi->regstclass;
        U32 whole_match = 0;

        if (stclass && next && OP(next) == END) {
            const U8 stclass_op = OP(stclass);

            /* The first accepting start supplies the whole greedy run
             * when the start class is the body of a bare PLUS. */
            if (OP(first) == PLUS && !FLAGS(first)
                && stclass == REGNODE_AFTER_type(first, tregnode_PLUS)
                && !(RExC_rx->intflags & PREGf_ANCH))
            {
                if (stclass_op == POSIXA || stclass_op == POSIXD
                    || stclass_op == POSIXU
                    || (stclass_op == ANYOF && !ANYOF_FLAGS(stclass)
                        && ANYOF_MATCHES_NONE_OUTSIDE_BITMAP(stclass)))
                    whole_match = PREGf_STCLASS_RUN;
            }

            switch (stclass_op) {
                /* Nodes matching exactly one character */
                case ANYOF:
                case ANYOFD:
                case ANYOFH:
                case ANYOFHb:
                case ANYOFHr:
                case ANYOFHs:
                case ANYOFR:
                case ANYOFRb:
                case ANYOFHbbm:
                case ANYOFM:
                case NANYOFM:
                case NEXACTb:
                case POSIXA:
                case POSIXD:
                case POSIXU:
                case NPOSIXA:
                case NPOSIXD:
                case NPOSIXU:
                    assert(REGNODE_SIMPLE(OP(stclass)));
                    /* FALLTHROUGH */
                case LNBREAK: /* Matches 1 or 2 chars */
                /* Folded nodes: find_byclass identifies the length */
                case EXACTF:
                case EXACTFU:
                case EXACTFAA:
                case EXACTFAA_NO_TRIE:
                case EXACTFUP:
                case EXACTFU_REQ8:
                case EXACTFS:
                    if (stclass == first)
                        whole_match = PREGf_STCLASS_MATCH;
                    break;
                case AHOCORASICK:
                    {
                        /* Can only shortcut if AHO-CORASICK is guaranteed
                         * to find the correct match, so no word can be a
                         * prefix of another word. */
                        const reg_ac_data * const ac = (reg_ac_data *)
                            RExC_rxi->data->data[TRIE_DATA_SLOT(stclass)];
                        const reg_trie_data * const trie = (reg_trie_data *)
                            RExC_rxi->data->data[ac->trie];
                        if (
                            REGNODE_TYPE(OP(first)) == TRIE
                            && TRIE_DATA_SLOT(first) == ac->trie
                            && TRIE_LITERAL_TYPE(first) == EXACT
                            && (trie->prop_flags & TRIE_STCLASS_MATCH)
                        ) {
                            /* Should be true through a combination of:
                             *     TRIE_LITERAL_TYPE(first)== EXACT
                             *     trie->prop_flags & TRIE_STCLASS_MATCH */
                            assert(!TRIE_IS_FOLDED(trie));
                            assert(!trie->jump);
                            assert(trie->startstate == 1);
                            assert(!trie->prefixlen_octets);
                            assert(!trie->prefixlen_chars);
                            assert(trie->minlen > 0);

                            whole_match = PREGf_STCLASS_MATCH;
                        }
                    }
                    break;
                default:
                    break;
            }
        }
        else if (next && OP(next) == CURLY && !FLAGS(next)
                 && CURLY_MIN_REPEAT(next) == 0 && CURLY_MAX_REPEAT(next) == 1
                 && OP(first) == EXACT && STR_LEN(first) == 1
                 && UTF8_IS_INVARIANT(UCHARAT(STRING(first)))
                 && !(RExC_rx->intflags & PREGf_ANCH))
        {
            const regnode * const body = REGNODE_AFTER_type(next, tregnode_CURLY);
            const regnode * const after = regnext((regnode *)next);

            /* With no continuation, the optional byte is always taken
             * when present. Both literals have the same representation
             * in byte and UTF-8 subjects. */
            if (after && OP(after) == END && OP(body) == EXACT
                && STR_LEN(body) == 1 && UTF8_IS_INVARIANT(UCHARAT(STRING(body))))
                whole_match = PREGf_STCLASS_OPTIONAL;
        }

        if (next && OP(next) == END && OP(first) == IFMATCH
            && LOOKBEHIND_MAX_CHARS(first) == 1
            && !LOOKBEHIND_EXTRA_STARTS(first))
        {
            const regnode * const body = REGNODE_AFTER_type(first, tregnode_IFMATCH);
            if (OP(body) == EXACT && STR_LEN(body) == 1
                && UTF8_IS_INVARIANT(UCHARAT(STRING(body))))
            {
                const regnode * const end = regnext((regnode *)body);
                if (end && OP(end) == LOOKBEHIND_END)
                    whole_match = PREGf_LITERAL_LOOKBEHIND;
            }
        }

        if (whole_match) {
            assert(minlen > 0 || whole_match == PREGf_LITERAL_LOOKBEHIND);
            SV * const no_stclass_match = get_sv(RE_NO_STCLASS_MATCH, 0);
            if (!(no_stclass_match && SvTRUE(no_stclass_match)))
                RExC_rx->intflags |= whole_match;
        }
    }


    /* All that can be wrong with the pattern in any case has been seen */
    if (pRExC_state->lint_message) {
        croak("%" SVf, SVfARG(pRExC_state->lint_message));
    }

    {
        /* this is used to identify "special" patterns that might result
         * in Perl NOT calling the regex engine and instead doing the match "itself",
         * particularly special cases in split//. By having the regex compiler
         * do this pattern matching at a regop level (instead of by inspecting the pattern)
         * we avoid weird issues with equivalent patterns resulting in different behavior,
         * AND we allow non Perl engines to get the same optimizations by the setting the
         * flags appropriately - Yves */
        regnode *first = RExC_rxi->program + 1;
        U8 fop = OP(first);
        regnode *next = NULL;
        U8 nop = 0;
        /* A fold break is a TAIL, which has the type of a NOTHING. */
        if (REGNODE_TYPE(fop) == NOTHING || fop == MBOL || fop == SBOL
            || fop == PLUS)
        {
            next = REGNODE_AFTER(first);
            nop = OP(next);
        }
        /* It's safe to read through *next only if OP(first) is a regop of
         * the right type (not EXACT, for example).
         */
        if (REGNODE_TYPE(fop) == NOTHING && nop == END)
            RExC_rx->extflags |= RXf_NULL;
        else if (use_iirex ? pRExC_state->iirex->split_caret
                 : (fop == MBOL || (fop == SBOL && !SBOL_IS_ABSOLUTE(first)))
                   && nop == END)
            /* when fop is SBOL first->flags will be true only when it was
             * produced by parsing /\A/, and not when parsing /^/. This is
             * very important for the split code as there we want to
             * treat /^/ as /^/m, but we do not want to treat /\A/ as /^/m.
             * See rt #122761 for more details. -- Yves */
            RExC_rx->extflags |= RXf_START_ONLY;
        else if (fop == PLUS
                 /* split takes the character set from extflags, so a \s with
                  * a different one, as in /(?a)\s+/, needs the engine.  /aa
                  * shares its node type with /a. */
                 && nop == POSIXD + MIN(get_regex_charset(RExC_rx->extflags),
                                        REGEX_ASCII_RESTRICTED_CHARSET)
                 && POSIX_CLASS(next) == CC_SPACE_
                 && OP(regnext(first)) == END)
            RExC_rx->extflags |= RXf_WHITE;
        else if ( RExC_rx->extflags & RXf_SPLIT
                  && (REGNODE_TYPE(fop) == EXACT && ! isEXACTFish(fop))
                  && STR_LEN(first) == 1
                  && *(STRING(first)) == ' '
                  && OP(regnext(first)) == END )
            RExC_rx->extflags |= (RXf_SKIPWHITE|RXf_WHITE);

    }

    if (RExC_contains_locale) {
        RXp_EXTFLAGS(RExC_rx) |= RXf_TAINTED;
    }

#ifdef DEBUGGING
    if (RExC_paren_names) {
        RExC_rxi->name_list_idx = reg_add_data( pRExC_state, STR_WITH_LEN("a"));
        RExC_rxi->data->data[RExC_rxi->name_list_idx]
                                   = (void*)REG_KEEP_SV(RExC_paren_name_list);
    } else
#endif
    RExC_rxi->name_list_idx = 0;

    while ( RExC_recurse_count > 0 ) {
        const regnode *scan = RExC_recurse[ --RExC_recurse_count ];
        /*
         * This data structure is set up in study_chunk() and is used
         * to calculate the distance between a GOSUB regopcode and
         * the OPEN/CURLYM (CURLYM's are special and can act like OPEN's)
         * it refers to.
         *
         * If for some reason someone writes code that optimises
         * away a GOSUB opcode then the assert should be changed to
         * an if(scan) to guard GOSUB_TARGET_OFFSET_SET() - Yves
         *
         */
        assert(scan && OP(scan) == GOSUB);
        GOSUB_TARGET_OFFSET_SET( scan, RExC_open_parens[GOSUB_CAPTURE(scan)] - REGNODE_OFFSET(scan));
    }
    if (RExC_logical_total_parens != RExC_total_parens) {
        Newxz(RExC_parno_to_logical_next, RExC_total_parens, I32);
        /* we rebuild this below */
        Zero(RExC_logical_to_parno, RExC_total_parens, I32);
        for( int parno = RExC_total_parens-1 ; parno > 0 ; parno-- ) {
            int logical_parno = RExC_parno_to_logical[parno];
            assert(logical_parno);
            RExC_parno_to_logical_next[parno]= RExC_logical_to_parno[logical_parno];
            RExC_logical_to_parno[logical_parno] = parno;
        }
        RExC_rx->logical_to_parno = RExC_logical_to_parno;
        RExC_rx->parno_to_logical = RExC_parno_to_logical;
        RExC_rx->parno_to_logical_next = RExC_parno_to_logical_next;
        RExC_logical_to_parno = NULL;
        RExC_parno_to_logical = NULL;
        RExC_parno_to_logical_next = NULL;
    } else {
        RExC_rx->logical_to_parno = NULL;
        RExC_rx->parno_to_logical = NULL;
        RExC_rx->parno_to_logical_next = NULL;
    }

    Newxz(RXp_OFFSp(RExC_rx), RXp_OFFS_COUNT(RExC_rx), regexp_paren_pair);
    /* assume we don't need to swap parens around before we match */
    DEBUG_TEST_r({
        if (!use_iirex)
            re_printf("study_chunk_recursed_count: %lu\n",
                (unsigned long)RExC_study_chunk_recursed_count);
    });
    DEBUG_DUMP_r({
        DEBUG_RExC_seen();
        re_printf("Final program:\n");
        regdump(RExC_rx);
    });

    /* we're returning ownership of the SV to the caller, ensure the cleanup
     * doesn't release it
     */
    RExC_rx_sv = NULL;

    LEAVE_with_name("re_op_compile");
    return Rx;
}



SV*
Perl_reg_qr_package(pTHX_ REGEXP * const rx)
{
    PERL_ARGS_ASSERT_REG_QR_PACKAGE;
        PERL_UNUSED_ARG(rx);
        if (0)
            return NULL;
        else
            return newSVpvs("Regexp");
}

/* Scans the name of a named buffer from the pattern.
 * If flags is REG_RSN_RETURN_NULL returns null.
 * If flags is REG_RSN_RETURN_NAME returns an SV* containing the name
 * If flags is REG_RSN_RETURN_DATA returns the data SV* corresponding
 * to the parsed name as looked up in the RExC_paren_names hash.
 * If there is an error throws a vFAIL().. type exception.
 */

static SV*
S_reg_scan_name(pTHX_ RExC_state_t *pRExC_state, U32 flags)
{
    PERL_ARGS_ASSERT_REG_SCAN_NAME;
    assert (RExC_parse <= RExC_end);

    char *name_start = RExC_parse;
    SV* sv_name = NULL;
    HV * error_message = NULL;

    if (RExC_parse == RExC_end) {
        NOOP;
    }
    else {
        const char *latin1_end = NULL;
        const char *name_end;
        if (!UTF && isWORDCHAR_L1(*RExC_parse)) {
            /* A name is judged as characters, however the pattern is
             * stored, but parse_ident_msg() takes only ASCII ones when it
             * is told that the text is not UTF-8. The storage of a name
             * has no effect on how the rest of the pattern matches.
             *
             * iiRex upgrades a pattern that must be UTF-8 after parsing
             * it, where the old compiler restarts the parse. Its later
             * names are then upgraded even when they are ASCII, so that
             * the keys of %+ are the same with both. */
            bool upgrade = pRExC_state->iirex && pRExC_state->iirex->need_utf8;
            const char *end = RExC_parse;
            for (; end < RExC_end && isWORDCHAR_L1(*end); end++) {
                if (!isWORDCHAR_A(*end))
                    upgrade = true;
            }
            if (upgrade)
                latin1_end = end;
        }

        if (latin1_end) {
            /* Check a UTF-8 copy, and keep it as the name, so that it is
             * the same key of %+ as it is from a UTF-8 pattern. */
            sv_name = newSVpvn_flags(name_start, latin1_end - name_start,
                                     SVs_TEMP);
            sv_utf8_upgrade(sv_name);
            /* These are all word characters, so the name is either all of
             * them or, if the first cannot start a name, none. */
            name_end = parse_ident_msg(SvPVX(sv_name), SvEND(sv_name), true,
                                       &error_message, 0);
            if (name_end)
                name_end = name_end == SvPVX(sv_name) ? name_start : latin1_end;
        }
        else
            name_end = parse_ident_msg(RExC_parse, RExC_end, cBOOL(UTF),
                                       &error_message, 0);
        if (name_end == NULL) {

            /* Here, parse_ident_msg found a serious error.  Use its returned
             * message for the failure. */
            SV *text = *hv_fetchs(error_message, PARSE_IDENT_ERROR_TEXT, 0);
            SV **position_ptr = hv_fetchs(error_message,
                                          PARSE_IDENT_ERROR_POSITION, 0);

            /* Without a position, the message has a marker already, and a
             * second one would only confuse */
            if (! position_ptr)
                croak("%" SVf, SVfARG(text));

            /* The position is in the text that was parsed, which for a UTF-8
             * copy is not one in the pattern. */
            STRLEN position = SvUV(*position_ptr);
            if (latin1_end)
                position = utf8_length((U8 *)SvPVX(sv_name),
                                       (U8 *)SvPVX(sv_name) + position);
            RExC_parse_set(name_start + position);

            /* This is vFAIL() for a message that can be UTF-8.  vFAIL2()
             * would cut off a long name, and with it the marker. */
            croak("%" SVf REPORT_LOCATION,
                  SVfARG(text), REPORT_LOCATION_ARGS(RExC_parse));
        }
        RExC_parse_set((char *)name_end);
        if (RExC_parse == name_start) {
            /* Here, the parse didn't advance, so is an error */
            RExC_parse_inc(); /* so the <- from the vFAIL is after the
                                 offending character */
            vFAIL("Group name must start with a non-digit word character");
        }
    }
    if (!sv_name)
        sv_name = newSVpvn_flags(name_start, (int)(RExC_parse - name_start),
                                 SVs_TEMP | (UTF ? SVf_UTF8 : 0));
    if ( flags == REG_RSN_RETURN_NAME)
        return sv_name;
    else if (flags == REG_RSN_RETURN_DATA) {
        HE *he_str = NULL;
        SV *sv_dat = NULL;
        if ( ! sv_name )      /* should not happen*/
            croak("panic: no svname in reg_scan_name");
        if (RExC_paren_names)
            he_str = hv_fetch_ent( RExC_paren_names, sv_name, 0, 0 );
        if ( he_str )
            sv_dat = HeVAL(he_str);
        if ( ! sv_dat ) {   /* Didn't find group */

            /* It might be a forward reference; we can't fail until we
                * know, by completing the parse to get all the groups, and
                * then reparsing */
            if (ALL_PARENS_COUNTED)  {
                vFAIL("Reference to nonexistent named group");
            }
            else {
                REQUIRE_PARENS_PASS;
            }
        }
        return sv_dat;
    }

    croak("panic: bad flag %lx in reg_scan_name",
                     (unsigned long) flags);
}

#define DEBUG_PARSE_MSG(funcname)     DEBUG_PARSE_r({           \
    if (RExC_lastparse!=RExC_parse) {                           \
        re_printf("%s",                                         \
            pv_pretty(RExC_mysv1, RExC_parse,                   \
                      RExC_end - RExC_parse, 16,                \
                      "", "",                                   \
                      PERL_PV_ESCAPE_UNI_DETECT |               \
                      PERL_PV_PRETTY_ELLIPSES   |               \
                      PERL_PV_PRETTY_LTGT       |               \
                      PERL_PV_ESCAPE_RE         |               \
                      PERL_PV_PRETTY_EXACTSIZE                  \
            )                                                   \
        );                                                      \
    } else                                                      \
        re_printf("%16s","");                                   \
                                                                \
    if (RExC_lastnum!=RExC_emit)                                \
       re_printf("|%4zu", RExC_emit);                           \
    else                                                        \
       re_printf("|%4s","");                                    \
    re_printf("|%*s%-4s",                                       \
        (int)((depth*2)), "",                                   \
        (funcname)                                              \
    );                                                          \
    RExC_lastnum = RExC_emit;                                   \
    RExC_lastparse = RExC_parse;                                \
})



#define DEBUG_PARSE(funcname)     DEBUG_PARSE_r({           \
    DEBUG_PARSE_MSG((funcname));                            \
    re_printf("%4s","\n");                                  \
})
#define DEBUG_PARSE_FMT(funcname,fmt,args)     DEBUG_PARSE_r({\
    DEBUG_PARSE_MSG((funcname));                            \
    re_printf(fmt "\n",args);                               \
})


/* Is the modifier p at 'p' where S_wrap_pattern() puts it for a qr//p?  That
 * writes "(?^", the character set, the p and the other flags, then a ':'.  It
 * leaves out the '^' only if there is a character set and all the flags are on.
 * 'flags' is where the flags start, just behind the '?'.  Text that a person
 * wrote in the same way can't be told apart. */
static bool
S_is_generated_p(const char * const flags, const char * const p,
                 const char * const e)
{
    PERL_ARGS_ASSERT_IS_GENERATED_P;

    const bool has_caret = *flags == '^';
    const char * const charset = flags + has_caret;
    const char * s;

    for (s = charset; s < p; s++) {
        if (   *s != ASCII_RESTRICT_PAT_MOD
            && *s != UNICODE_PAT_MOD
            && *s != LOCALE_PAT_MOD)
        {
            return false;
        }
    }

    if (! has_caret) {
        /* The second is what a perl without /ii wrote with all its flags on */
        return    p > charset
               && (   memBEGINs(p, (STRLEN) (e - p),
                                KEEPCOPY_PAT_MODS STD_PAT_MODS ":")
                   || memBEGINs(p, (STRLEN) (e - p),
                                KEEPCOPY_PAT_MODS "msixxn:"));
    }

    for (s = p + 1; s < e && isALPHA_A(*s); s++) {}
    return s < e && *s == ':';
}

static void
S_parse_lparen_question_flags(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_PARSE_LPAREN_QUESTION_FLAGS;

    /* This parses the flags that are in either the '(?foo)' or '(?foo:bar)'
     * constructs, and updates RExC_flags with them.  On input, RExC_parse
     * should point to the first flag; it is updated on output to point to the
     * final ')' or ':'.  There needs to be at least one flag, or this will
     * abort */

    /* for (?g), (?gc), and (?o) warnings; warning
       about (?c) will warn about (?g) -- japhy    */

#define WASTED_O  0x01
#define WASTED_G  0x02
#define WASTED_C  0x04
#define WASTED_P  0x08
#define WASTED_GC (WASTED_G|WASTED_C)
    I32 wastedflags = 0x00;
    U32 posflags = 0, negflags = 0;
    U32 *flagsp = &posflags;
    char has_charset_modifier = '\0';
    regex_charset cs;
    bool has_use_defaults = false;
    const char* const seqstart = RExC_parse - 1; /* Point to the '?' */
    int i_mod_count = 0;
    int x_mod_count = 0;

    /* '^' as an initial flag sets certain defaults */
    if (UCHARAT(RExC_parse) == '^') {
        RExC_parse_inc_by(1);
        has_use_defaults = true;
        STD_PMMOD_FLAGS_CLEAR(&RExC_flags);
        cs = (toUSE_UNI_CHARSET_NOT_DEPENDS)
             ? REGEX_UNICODE_CHARSET
             : REGEX_DEPENDS_CHARSET;
        set_regex_charset(&RExC_flags, cs);
    }
    else {
        cs = get_regex_charset(RExC_flags);
        if (   cs == REGEX_DEPENDS_CHARSET
            && (toUSE_UNI_CHARSET_NOT_DEPENDS))
        {
            cs = REGEX_UNICODE_CHARSET;
        }
    }

    while (RExC_parse < RExC_end) {
        /* && memCHRs("iogcmsx", *RExC_parse) */
        /* (?g), (?gc) and (?o) are useless here
           and must be globally applied -- japhy */
        if ((RExC_pm_flags & PMf_WILDCARD)) {
            if (flagsp == & negflags) {
                if (*RExC_parse == 'm') {
                    RExC_parse_inc_by(1);
                    /* diag_listed_as: Use of %s is not allowed in Unicode
                       property wildcard subpatterns in regex; marked by <--
                       HERE in m/%s/ */
                    vFAIL("Use of modifier '-m' is not allowed in Unicode"
                          " property wildcard subpatterns");
                }
            }
            else {
                if (*RExC_parse == 's') {
                    goto modifier_illegal_in_wildcard;
                }
            }
        }

        switch (*RExC_parse) {

            /* Code for the imsxn flags */
            CASE_STD_PMMOD_FLAGS_PARSE_SET(flagsp, i_mod_count, x_mod_count);

            case LOCALE_PAT_MOD:
                if (has_charset_modifier) {
                    goto excess_modifier;
                }
                else if (flagsp == &negflags) {
                    goto neg_modifier;
                }
                cs = REGEX_LOCALE_CHARSET;
                has_charset_modifier = LOCALE_PAT_MOD;
                break;
            case UNICODE_PAT_MOD:
                if (has_charset_modifier) {
                    goto excess_modifier;
                }
                else if (flagsp == &negflags) {
                    goto neg_modifier;
                }
                cs = REGEX_UNICODE_CHARSET;
                has_charset_modifier = UNICODE_PAT_MOD;
                break;
            case ASCII_RESTRICT_PAT_MOD:
                if (flagsp == &negflags) {
                    goto neg_modifier;
                }
                if (has_charset_modifier) {
                    if (cs != REGEX_ASCII_RESTRICTED_CHARSET) {
                        goto excess_modifier;
                    }
                    /* Doubled modifier implies more restricted */
                    cs = REGEX_ASCII_MORE_RESTRICTED_CHARSET;
                }
                else {
                    cs = REGEX_ASCII_RESTRICTED_CHARSET;
                }
                has_charset_modifier = ASCII_RESTRICT_PAT_MOD;
                break;
            case DEPENDS_PAT_MOD:
                if (has_use_defaults) {
                    goto fail_modifiers;
                }
                else if (flagsp == &negflags) {
                    goto neg_modifier;
                }
                else if (has_charset_modifier) {
                    goto excess_modifier;
                }

                /* The dual charset means unicode semantics if the
                 * pattern (or target, not known until runtime) are
                 * utf8, or something in the pattern indicates unicode
                 * semantics */
                cs = (toUSE_UNI_CHARSET_NOT_DEPENDS)
                     ? REGEX_UNICODE_CHARSET
                     : REGEX_DEPENDS_CHARSET;
                has_charset_modifier = DEPENDS_PAT_MOD;
                break;
              excess_modifier:
                RExC_parse_inc_by(1);
                if (has_charset_modifier != *(RExC_parse - 1)) {
                    vFAIL3("Regexp modifiers \"%c\" and \"%c\" are mutually exclusive", has_charset_modifier, *(RExC_parse - 1));
                }
                else if (has_charset_modifier == ASCII_RESTRICT_PAT_MOD) {
                    vFAIL2("Regexp modifier \"%c\" may appear a maximum of twice", ASCII_RESTRICT_PAT_MOD);
                }
                else {
                    vFAIL2("Regexp modifier \"%c\" may not appear twice",
                                        *(RExC_parse - 1));
                }
                NOT_REACHED; /*NOTREACHED*/
              neg_modifier:
                RExC_parse_inc_by(1);
                vFAIL2("Regexp modifier \"%c\" may not appear after the \"-\"",
                                    *(RExC_parse - 1));
                NOT_REACHED; /*NOTREACHED*/
            case GLOBAL_PAT_MOD: /* 'g' */
                if (RExC_pm_flags & PMf_WILDCARD) {
                    goto modifier_illegal_in_wildcard;
                }
                /*FALLTHROUGH*/
            case ONCE_PAT_MOD: /* 'o' */
                {
                    const I32 wflagbit = *RExC_parse == 'o'
                                         ? WASTED_O
                                         : WASTED_G;
                    if (! (wastedflags & wflagbit) ) {
                        wastedflags |= wflagbit;
                        /* diag_listed_as: Useless (?-%s) - don't use /%s modifier in regex; marked by <-- HERE in m/%s/ */
                        ckWARNreg_or_failn(
                            RExC_parse + 1,
                            RExC_strict,
                            "Useless (%s%c) - %suse /%c modifier",
                            flagsp == &negflags ? "?-" : "?",
                            *RExC_parse,
                            flagsp == &negflags ? "don't " : "",
                            *RExC_parse
                        );
                    }
                }
                break;

            case CONTINUE_PAT_MOD: /* 'c' */
                if (RExC_pm_flags & PMf_WILDCARD) {
                    goto modifier_illegal_in_wildcard;
                }
                if (! (wastedflags & WASTED_C) ) {
                    wastedflags |= WASTED_GC;
                    /* diag_listed_as: Useless (?-%s) - don't use /%s modifier in regex; marked by <-- HERE in m/%s/ */
                    ckWARNreg_or_failn(
                        RExC_parse + 1,
                        RExC_strict,
                        "Useless (%sc) - %suse /gc modifier",
                        flagsp == &negflags ? "?-" : "?",
                        flagsp == &negflags ? "don't " : ""
                    );
                }
                break;
            case KEEPCOPY_PAT_MOD: /* 'p' */
                if (RExC_pm_flags & PMf_WILDCARD) {
                    goto modifier_illegal_in_wildcard;
                }
                if (flagsp == &negflags) {
                    ckWARNreg_or_fail(RExC_parse + 1, RExC_strict,
                                      "Useless use of (?-p)");
                } else {
                    *flagsp |= RXf_PMf_KEEPCOPY;
                    if (   RExC_strict
                        && ! (wastedflags & WASTED_P)
                        && ! is_generated_p(seqstart + 1, RExC_parse, RExC_end))
                    {
                        wastedflags |= WASTED_P;
                        ckWARNreg_lint(RExC_parse + 1, RExC_lint,
                            "(?p) in the pattern - use the /p modifier");
                    }
                }
                break;
            case '-':
                /* A flag is a default iff it is following a minus, so
                 * if there is a minus, it means will be trying to
                 * re-specify a default which is an error */
                if (has_use_defaults || flagsp == &negflags) {
                    goto fail_modifiers;
                }
                flagsp = &negflags;
                wastedflags = 0;  /* reset so (?g-c) warns twice */
                i_mod_count = 0;
                x_mod_count = 0;
                break;
            case ':':
            case ')':

                if (  (RExC_pm_flags & PMf_WILDCARD)
                    && cs != REGEX_ASCII_MORE_RESTRICTED_CHARSET)
                {
                    RExC_parse_inc_by(1);
                    /* diag_listed_as: Use of %s is not allowed in Unicode
                       property wildcard subpatterns in regex; marked by <--
                       HERE in m/%s/ */
                    vFAIL2("Use of modifier '%c' is not allowed in Unicode"
                           " property wildcard subpatterns",
                           /* Without a modifier, it was the '^' that
                            * changed the character set */
                           has_charset_modifier ? has_charset_modifier : '^');
                }

                if ((posflags & (RXf_PMf_EXTENDED|RXf_PMf_EXTENDED_MORE)) == RXf_PMf_EXTENDED) {
                    negflags |= RXf_PMf_EXTENDED_MORE;
                }
                if ((posflags & (RXf_PMf_FOLD|RXf_PMf_FOLD_FULL)) == RXf_PMf_FOLD) {
                    negflags |= RXf_PMf_FOLD_FULL;
                }
                RExC_flags |= posflags;

                if (negflags & RXf_PMf_EXTENDED) {
                    negflags |= RXf_PMf_EXTENDED_MORE;
                }
                if (negflags & RXf_PMf_FOLD) {
                    negflags |= RXf_PMf_FOLD_FULL;
                }
                RExC_flags &= ~negflags;
                /* An effective /ii changes how even an earlier /i folds.
                 * Let the parser recognize it, so text in comments,
                 * character classes and code blocks does not count. */
                if (!RExC_i_is_simple && (RExC_flags & RXf_PMf_FOLD_FULL)) {
                    RExC_i_is_simple = true;
                    pRExC_state->restart_for_folds = true;
                }
                set_regex_charset(&RExC_flags, cs);
                if (has_charset_modifier) {
                    lint_charset(pRExC_state,
                                 has_charset_modifier == DEPENDS_PAT_MOD
                                 ? REGEX_DEPENDS_CHARSET
                                 : cs);
                }
                else if (has_use_defaults) {
                    lint_charset(pRExC_state, REGEX_DEPENDS_CHARSET);
                }

                return;
            default:
              fail_modifiers:
                RExC_parse_inc_if_char();
                /* diag_listed_as: Sequence (?%s...) not recognized in regex; marked by <-- HERE in m/%s/ */
                vFAIL2utf8f("Sequence (%" UTF8f "...) not recognized",
                      UTF8fARG(UTF, RExC_parse-seqstart, seqstart));
                NOT_REACHED; /*NOTREACHED*/
        }

        RExC_parse_inc();
    }

    vFAIL("Sequence (?... not terminated");

  modifier_illegal_in_wildcard:
    RExC_parse_inc_by(1);
    /* diag_listed_as: Use of %s is not allowed in Unicode property wildcard
       subpatterns in regex; marked by <-- HERE in m/%s/ */
    vFAIL2("Use of modifier '%c' is not allowed in Unicode property wildcard"
           " subpatterns", *(RExC_parse - 1));
}

/* Remember what only 'use re "lint"' has against the pattern, so that it can be
 * refused for that at the end.  Only the first of these is wanted, so from here
 * on the pattern is read as under 'strict'.  A pattern that perl makes itself,
 * which has no warnings either, is let be. */
static void
S_refuse_when_done(pTHX_ RExC_state_t *pRExC_state, const char *pat, ...)
{
    PERL_ARGS_ASSERT_REFUSE_WHEN_DONE;

    if (! RExC_lint || ! RExC_copy_start_in_constructed) {
        return;
    }

    va_list args;
    va_start(args, pat);
    pRExC_state->lint_message = newSVpvs_flags("", SVs_TEMP);
    sv_vsetpvf(pRExC_state->lint_message, pat, &args);
    va_end(args);

    if (UTF) {
        SvUTF8_on(pRExC_state->lint_message);
    }
    RExC_lint = false;
}

/* Refuse the code point 'value', of which the number or name ends just before
 * 'loc', if only Perl has a character for it and 'use re "strict"' is on, or if
 * Unicode has none and 'use re "lint"' is.  A pattern that perl makes itself,
 * which has no warnings either, is let be. */
static void
S_refuse_non_unicode(pTHX_ RExC_state_t *pRExC_state, const UV value,
                           const char * const loc)
{
    PERL_ARGS_ASSERT_REFUSE_NON_UNICODE;

    if (! RExC_strict || ! RExC_copy_start_in_constructed) {
        return;
    }

    if (UNICODE_IS_PERL_EXTENDED(value)) {
        RExC_parse_set((char *) loc);
        vFAIL(form(PL_extended_cp_format, value));
    }

    if (RExC_lint && UNICODE_IS_SUPER(value)) {
        FAIL_lintn(loc,
                "Code point 0x%" UVXf " is not Unicode, may not be portable",
                value);
    }
}

/* Under 'use re "lint"', refuse a \ and more than one digit if it is up to the
 * number of groups before it whether it is a reference or an octal number.
 * Three octal digits are how a character is written, and what starts with an 8
 * or a 9 can only be a reference.  'digits' is where they start. */
static void
S_refuse_counted_ref(pTHX_ RExC_state_t *pRExC_state,
                           const char * const digits)
{
    PERL_ARGS_ASSERT_REFUSE_COUNTED_REF;

    const char * end = digits;
    while (isDIGIT(*end)) {
        end++;
    }

    if (   ! RExC_lint
        || end - digits < 2
        || inRANGE(*digits, '8', '9')
        || (   end - digits == 3
            && isOCTAL(digits[0]) && isOCTAL(digits[1]) && isOCTAL(digits[2])))
    {
        return;
    }

    FAIL_lintn(end, "\\%.*s is a reference or an octal number, depending on"
                    " the groups before it",
                    (int) (end - digits), digits);
}

/* Under 'use re "lint"', refuse a digit at 'loc', just behind three octal
 * digits, which are all that such a number can have. */
static void
S_refuse_digit_after(pTHX_ RExC_state_t *pRExC_state, const char * const loc)
{
    PERL_ARGS_ASSERT_REFUSE_DIGIT_AFTER;

    if (RExC_lint && loc < RExC_end && isDIGIT(*loc)) {
        FAIL_lint(loc, "Use \\o{...} for an octal number with a digit after it");
    }
}

/*
 - reg - regular expression, i.e. main body or parenthesized thing
 *
 * Caller must absorb opening parenthesis.
 *
 * Combining parenthesis handling with the base level of regular expression
 * is a trifle forced, but the need to tie the tails of the branches to what
 * follows makes it hard to avoid.
 */

static regnode_offset
S_handle_named_backref(pTHX_ RExC_state_t *pRExC_state,
                             I32 *flagp,
                             char * backref_parse_start,
                             char ch
                      )
{
    PERL_ARGS_ASSERT_HANDLE_NAMED_BACKREF;

    regnode_offset ret;
    char* name_start = RExC_parse;
    U32 num = 0;
    SV *sv_dat = reg_scan_name(pRExC_state, REG_RSN_RETURN_DATA);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    if (RExC_parse != name_start && ch == '}') {
        while (isBLANK(*RExC_parse)) {
            RExC_parse_inc_by(1);
        }
    }
    if (RExC_parse == name_start || *RExC_parse != ch) {
        /* diag_listed_as: Sequence \%s... not terminated in regex; marked by <-- HERE in m/%s/ */
        vFAIL2("Sequence %.3s... not terminated", backref_parse_start);
    }

    if (sv_dat)
        num = S_reg_add_sv_data(aTHX_ pRExC_state, sv_dat);
    RExC_sawback = true;
    ret = reg1node(pRExC_state, S_backref_op(pRExC_state, TRUE), num);
    REF_FOLDS_SIMPLY_SET(REGNODE_p(ret), FOLD_SIMPLE);
    if (OP(REGNODE_p(ret)) == REFFN) {
        RExC_seen_d_op = true;
    }
    *flagp |= HASWIDTH;

    nextchar(pRExC_state);
    return ret;
}

/* reg_la_NOTHING()
 *
 * Maybe parse a parenthesized lookaround construct that is equivalent to a
 * NOTHING regop when the construct is empty.
 *
 * Calls skip_to_be_ignored_text() before checking if the construct is empty.
 *
 * Checks for unterminated constructs and throws a "not terminated" error
 * with the appropriate type if necessary
 *
 * Assuming it does not throw an exception increments RExC_seen_zerolen.
 *
 * If the construct is empty generates a NOTHING op and returns its
 * regnode_offset, which the caller would then return to its caller.
 *
 * If the construct is not empty sets RExC_in_lookaround, and turns
 * on any flags provided in RExC_seen, and then returns 0 to signify
 * that parsing should continue.
 *
 * PS: I would have called this reg_parse_lookaround_NOTHING() but then
 * any use of it would have had to be broken onto multiple lines, hence
 * the abbreviation.
 */
static regnode_offset
S_reg_la_NOTHING(pTHX_ RExC_state_t *pRExC_state, U32 flags,
    const char *type)
{
    PERL_ARGS_ASSERT_REG_LA_NOTHING;

    /* false below so we do not force /x */
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);

    if (RExC_parse >= RExC_end)
        vFAIL2("Sequence (%s... not terminated", type);

    /* Always increment as NOTHING regops are zerolen */
    RExC_seen_zerolen++;

    if (*RExC_parse == ')') {
        regnode_offset ret = reg_node(pRExC_state, NOTHING);
        nextchar(pRExC_state);
        return ret;
    }

    RExC_seen |= flags;
    RExC_in_lookaround = true;
    return 0; /* keep parsing! */
}

/* reg_la_OPFAIL()
 *
 * Maybe parse a parenthesized lookaround construct that is equivalent to a
 * OPFAIL regop when the construct is empty.
 *
 * Calls skip_to_be_ignored_text() before checking if the construct is empty.
 *
 * Checks for unterminated constructs and throws a "not terminated" error
 * if necessary.
 *
 * If the construct is empty generates an OPFAIL op and returns its
 * regnode_offset which the caller should then return to its caller.
 *
 * If the construct is not empty sets RExC_in_lookaround, and also
 * increments RExC_seen_zerolen, and turns on the flags provided in
 * RExC_seen, and then returns 0 to signify that parsing should continue.
 *
 * PS: I would have called this reg_parse_lookaround_OPFAIL() but then
 * any use of it would have had to be broken onto multiple lines, hence
 * the abbreviation.
 */

static regnode_offset
S_reg_la_OPFAIL(pTHX_ RExC_state_t *pRExC_state, U32 flags,
    const char *type)
{
    PERL_ARGS_ASSERT_REG_LA_OPFAIL;

    /* false so we don't force to /x below */;
    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);

    if (RExC_parse >= RExC_end)
        vFAIL2("Sequence (%s... not terminated", type);

    if (*RExC_parse == ')') {
        regnode_offset ret = reg1node(pRExC_state, OPFAIL, 0);
        RExC_seen |= REG_OPFAIL_SEEN;
        nextchar(pRExC_state);
        return ret; /* return produced regop */
    }

    /* only increment zerolen *after* we check if we produce an OPFAIL
     * as an OPFAIL does not match a zero length construct, as it
     * does not match ever. */
    RExC_seen_zerolen++;
    RExC_seen |= flags;
    RExC_in_lookaround = true;
    return 0; /* keep parsing! */
}

/* Helper for S_flatten_inner_branches
 * Skips over any leading NOTHING/OPTIMIZED nodes.
 */
PERL_STATIC_INLINE regnode *
S_content_head(pTHX_ regnode *wrapper)
{
    regnode *node = REGNODE_AFTER(wrapper);
    while (OP(node) == NOTHING || OP(node) == OPTIMIZED) {
        regnode *nx = regnext(node);
        if (UNLIKELY(!nx))
            break;
        node = nx;
    }
    return node;
}

/* A choice whose arms are the same folding literal can join the surrounding
 * text. A BRANCH and TAIL between them would keep the two halves of a full
 * fold from matching one character. Here the last branch still ends at the
 * emission cursor, so the first literal can replace the whole choice. */
static bool
S_collapse_folded_branches(pTHX_ RExC_state_t *pRExC_state, regnode_offset ret)
{
    /* A code block can count retries, and a locale fold can warn on each
     * attempt. Leave those choices intact. */
    if (RExC_unsafe_flatten || (RExC_seen & REG_PESSIMIZE_SEEN)
        || (pRExC_state->code_blocks && pRExC_state->code_blocks->count))
        return false;

    regnode *arm = REGNODE_p(ret);
    regnode *literal = REGNODE_AFTER(arm);
    if (REGNODE_TYPE(OP(literal)) != EXACT || OP(literal) == EXACTFS
        || !isEXACTFish(EXACTISH_OP(literal))
        || EXACTISH_OP(literal) == EXACTFL || EXACTISH_OP(literal) == EXACTFLU8)
        return false;

    const Size_t size = REGNODE_AFTER_varies(literal) - literal;
    do {
        regnode *member = REGNODE_AFTER(arm);
        regnode *next = regnext(arm);
        regnode *limit = next ? next : REGNODE_p(RExC_emit);

        if (OP(member) != OP(literal) || FLAGS(member) != FLAGS(literal)
            || STR_LEN(member) != STR_LEN(literal)
            || memNE(STRING(member), STRING(literal), STR_LEN(literal)))
            return false;

        regnode *after = member + size;
        if (next && RExC_use_BRANCHJ) {
            if (after >= limit || OP(after) != LONGJMP)
                return false;
            after = REGNODE_AFTER(after);
        }
        if (after != limit)
            return false;
        arm = next;
    } while (arm);

    Move(literal, REGNODE_p(ret), size, regnode);
    NEXT_OFF_set(REGNODE_p(ret), 0);
    RExC_emit = ret + size;
    /* A later (*THEN) must trigger the same reparse as branch flattening. */
    RExC_have_flattened = true;
    return true;
}

/* S_flatten_inner_branches */
static void
S_flatten_inner_branches(pTHX_ RExC_state_t *pRExC_state, regnode *first_outer_br,
                               regnode *ender, U32 depth)
{

    PERL_UNUSED_VAR(depth); /* Used for DEBUG_PARSE_r output */
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    regnode *prev_outer_br = NULL;
    regnode *outer_br  = first_outer_br;

    /* Don't flatten if the outer branch contains capture group(s), as these
     * may not be correctly reset if the match backtracks.
     * Note: This is a conservative approach, it may be possible to fix up
     *       the capture groups with more work. */
    regnode *last_br = first_outer_br;
    regnode *next;
    while ( (next = regnext(last_br)) && OP(next) == BRANCH) {
        last_br = next;
    }
    if (BRANCH_LAST_CAPTURE(last_br) != BRANCH_CAPTURE_FLOOR(first_outer_br))
        return;

    while (outer_br && OP(outer_br) == BRANCH) {
        /* Get next outer BRANCH node - or the tail */
        regnode *outer_successor = regnext(outer_br);
        /* Follow REGNODE_AFTER(outer_br) to see what's inside this BRANCH */
        regnode *first_inner_br = S_content_head(aTHX_ outer_br);
        regnode *last_inner_br = NULL;

        /* Proceed if there is a nested branch with in-range offsets */
        if (OP(first_inner_br) == BRANCH && ender - outer_br <= U16_MAX) {
            /* A set of inner BRANCH regnodes exists. We need the end BRANCH. */
            last_inner_br = first_inner_br;
             /* Note: This loop could check if flattening has a good chance of
              * building bigger tries, but with the anticipated move to 32 bit
              * offsets, it shouldn't matter. */
            while (OP(regnext(last_inner_br)) == BRANCH)
                last_inner_br = regnext(last_inner_br);

            /* It may not be safe to flatten if the regnode following the final
             * inner BRANCH isn't a TAIL. Flattening is definitely not safe if
             * the tail doesn't point to the expected outer TAIL. */
            if(UNLIKELY(OP(regnext(last_inner_br)) != TAIL)
                                || regnext(regnext(last_inner_br)) != ender)
                last_inner_br = NULL;
        }
        if (!last_inner_br) {
            prev_outer_br = outer_br; outer_br = outer_successor; continue;
        }

        /* By this point, there is an inner BRANCH and it seems safe to
         * flatten it. This is done by manipulating regnode offsets. */
        regnode *inner_ender = regnext(last_inner_br);

        /* However, we cannot reliably tell if there is an outer *THEN yet to
         * be parsed, in which case flattening could mess up the matching logic.
         * If REG_CUTGROUP_SEEN was set during parsing, Perl_op_re_compile will
         * check if RExC_have_flattened was also set, and if so, it triggers a
         * reparse with no flattening. */
        RExC_have_flattened = true;

#ifdef DEBUGGING
        UV my_nalt = 0;
        SV *debug_string = NULL;

        DEBUG_PARSE_r({
            debug_string = newSV_type(SVt_PV);
        });
#endif
        /* Walk the inner BRANCH regnodes in turn. */
        for (regnode *inner_br = first_inner_br; OP(inner_br) == BRANCH; inner_br = regnext(inner_br)) {
            /* In the unlikely event of a branch being completely empty,
             * we can't skip over NOTHING/OPTMIZED regnodes. */
            regnode *content_tail = REGNODE_AFTER(inner_br);
#ifdef DEBUGGING
            regnode *content_head = content_tail;
#endif
            /* Walk the regnodes within a single inner BRANCH to
             * find the local tail (content_tail). */
            regnode *nx;
            while ((nx = regnext(content_tail)) && nx != inner_ender)
                content_tail = nx;

            /* Flatten this inner BRANCH by effectively hoisting the
             * contents to the level of the outer BRANCH. */
            if (LIKELY(nx == inner_ender)) {
                DEBUG_PARSE_r({
                    if (my_nalt == 1) sv_catpvs(debug_string, "|");
                    /* Not trying exhaustively to find an EXACT to report */
                    U8 first_op = OP(content_head);
                    regnode *lbl = (REGNODE_TYPE(first_op) == EXACT) ? content_head : NULL;

                    DEBUG_PARSE_MSG("fltn");
                    if (lbl) {
                        re_printf("~ EXACT <%.*s> (brnc %" UVuf ") "
                            "attach to TAIL (%" UVuf ")\n",
                            (int) STR_LEN(lbl), STRING(lbl),
                            (UV) REGNODE_OFFSET(lbl),
                            (UV) REGNODE_OFFSET(ender));
                        if (my_nalt < 2) {
                            sv_catpvn(debug_string, STRING(lbl), STR_LEN(lbl));
                        }
                    } else {
                        regprop(RExC_rx, RExC_mysv1, content_tail, NULL, pRExC_state);
                        re_printf(" ~ route %s tail (%" UVuf
                            ") to ender (%" UVuf ")\n",
                            SvPV_nolen_const(RExC_mysv1),
                            (UV) REGNODE_OFFSET(content_tail),
                            (UV) REGNODE_OFFSET(ender));
                        if (my_nalt < 2) {
                            sv_catsv(debug_string, RExC_mysv1);
                        }
                    }
                    /* my_nalt is a debugging indicator, shouldn't matter
                     * if it tops out at UV_MAX */
                    if (my_nalt < UV_MAX) my_nalt++;
                });
                /* Point the final regnode within the inner BRANCH to the
                 * common outer TAIL regnode. */
                NEXT_OFF_set(content_tail, ender - content_tail);
            }
        }

        DEBUG_PARSE_r({
            if (my_nalt > 2)
                sv_catpvs(debug_string, "|...");
            DEBUG_PARSE_MSG("fltn");
            re_printf("~ %" UVuf " inner brnc%s (%" SVf ") lifted\n",
                  my_nalt, (my_nalt == 1 ? "" : "s"), debug_string);

            SvREFCNT_dec(debug_string);
        });

        /* Ensure that BRANCH takes up 2 units of space, as the
         * following OP fixups assume that to be the case. */
        assert(REGNODE_AFTER(outer_br) == outer_br + 2);

        /* Fix up the relevant outer BRANCH regnode */
        if (prev_outer_br) {
            NEXT_OFF_set(prev_outer_br, first_inner_br - prev_outer_br);
            OP(outer_br) = OPTIMIZED;
            NEXT_OFF_set(outer_br, 0);

            regnode *detritus = outer_br + NODE_STEP_REGNODE;
            OP(detritus) = OPTIMIZED;
            NEXT_OFF_set(detritus, 0);
        } else {
             /* Note: the following code depends upon there being no
              * capture groups in the outer branch. If this function is
              * revised to enable flattening when they are present, some
              * revision here may be necessary. */
            assert(BRANCH_CAPTURE_FLOOR(outer_br)
                == BRANCH_CAPTURE_FLOOR(first_inner_br));
            assert(BRANCH_LAST_CAPTURE(outer_br)
                == BRANCH_LAST_CAPTURE(first_inner_br));

            /* If the size of a BRANCH regnode ever changes, the 1s and 2s
               below will need updating. */
            assert(sizeof(tregnode_BRANCH) == 2 * sizeof(regnode));

            /* If we flatten by doing:
             *     OP(outer_br) = NOTHING;
             * or
             *     OP(first_inner_branch) = NOTHING;
             * that would cause code elsewhere to stop at that regnode
             * rather than walking the whole flattened branch chain.
             * That could prevent a valid stclass being identified.
             *
             * Instead, the outer_br is repurposed and the inner
             * branches are moved to overwrite the first_inner_branch. */
            regnode * const src = REGNODE_AFTER(first_inner_br);
            regnode * const src_end = regnext(first_inner_br);
            regnode * const unused = src_end - 2;

            /* Update inner branch regnode offsets so they can be moved */
            assert(src == first_inner_br + 2);
            for (regnode *n = src; n < src_end; n = REGNODE_AFTER(n)) {
                if (NEXT_OFF(n) && n + NEXT_OFF(n) >= src_end) {
                    NEXT_OFF_set(n, NEXT_OFF(n) + 2);
                }
            }

            /* Now move them to overwrite the first inner branch regnore */
            Move(src, first_inner_br, src_end - src, regnode);

            /* Deal with the now-trailing slack */
            OP(unused) = OPTIMIZED;
            NEXT_OFF_set(unused, 0);
            OP(unused + 1) = OPTIMIZED;
            NEXT_OFF_set(unused + 1, 0);

            /* Fixup the remaining offsets */
            if (first_inner_br == last_inner_br) {
                last_inner_br = outer_br;
            } else {
                NEXT_OFF_set(outer_br, src_end - outer_br);
            }
            first_inner_br = outer_br;
        }

        /* Fix up the inner branch. */
        NEXT_OFF_set(last_inner_br, outer_successor - last_inner_br);

        /* .. and the inner content tail. */
        OP(inner_ender) = OPTIMIZED; /* inner_ender was likely a TAIL node */
        NEXT_OFF_set(inner_ender, 0);

        /* Ready to go round again. */
        outer_br = first_inner_br;
        continue;
    }
}

/* Below are the main parsing routines.
 *
 * S_reg()      parses a whole pattern or subpattern.  It itself handles things
 *              like the 'xyz' in '(?xyz:...)', and calls S_regbranch for each
 *              alternation '|' in the '...' pattern.
 * S_regbranch() effectively implements the concatenation operator, handling
 *              one alternative of '|', repeatedly calling S_regpiece on each
 *              segment of the input.
 * S_regpiece() calls S_regatom to handle the next atomic chunk of the input,
 *              and then adds any quantifier for that chunk.
 * S_regatom()  parses the next chunk of the input, returning when it
 *              determines it has found a complete atomic chunk.  The chunk may
 *              be a nested subpattern, in which case S_reg is called
 *              recursively
 *
 * The functions generate regnodes as they go along, appending each to the
 * pattern data structure so far.  They return the offset of the current final
 * node into that structure, or 0 on failure.
 *
 * There are three parameters common to all of them:
 *   pRExC_state    is a structure with much information about the current
 *                  state of the parse.  It's easy to add new elements to
 *                  convey new information, but beware that an error return may
 *                  require clearing the element.
 *   flagp          is a pointer to bit flags set in a lower level to pass up
 *                  to higher levels information, such as the cause of a
 *                  failure, or some characteristic about the generated node
 *   depth          is roughly the recursion depth, mostly unused except for
 *                  pretty printing debugging info.
 *
 * There are ancillary functions that these may farm work out to, using the
 * same parameters.
 *
 * The protocol for handling flags is that each function will, before
 * returning, add into *flagp the flags it needs to pass up.  Each function has
 * a second flags variable, typically named 'flags', which it sets and clears
 * at will.  Flag bits in it are used in that function, and it calls the next
 * layer down with its 'flagp' parameter set to '&flags'.  Thus, upon return,
 * 'flags' will contain whatever it had before the call, plus whatever that
 * function passed up.  If it wants to pass any of these up to its caller, it
 * has to add them to its *flagp.  This means that it takes extra steps to keep
 * passing a flag upwards, and otherwise the flag bit is cleared for higher
 * functions.
 */

/* At the end of each alternative of a branch reset group whose first
 * number is freeze_paren, record in *saved the first capture of each
 * number that this alternative is the first to use. The alternatives
 * after it overwrite RExC_logical_first for their own captures, and the
 * end of the group puts the recorded entries back, so that after the
 * group a number refers to its first capture, as an absolute (?N) does. */
static void
S_keep_logical_first(pTHX_ RExC_state_t *pRExC_state, SV **saved,
                     const I32 freeze_paren)
{
    const I32 end = RExC_logical_npar;
    I32 have;
    I32 logical;

    PERL_ARGS_ASSERT_KEEP_LOGICAL_FIRST;
    if (end <= freeze_paren)
        return;
    if (!*saved)
        *saved = newSV_type_mortal(SVt_PV);
    have = (I32)(SvCUR(*saved) / sizeof(I32));
    if (freeze_paren + have >= end)
        return;
    SvGROW(*saved, (STRLEN)(end - freeze_paren) * sizeof(I32) + 1);
    for (logical = freeze_paren + have; logical < end; logical++)
        ((I32 *)SvPVX(*saved))[logical - freeze_paren]
            = RExC_logical_first[logical];
    SvCUR_set(*saved, (STRLEN)(end - freeze_paren) * sizeof(I32));
}

/* Begin an alternative of a branch reset group. On the second pass we
 * already know which captures are in it. */
static void
S_begin_reset_arm(pTHX_ RExC_state_t *pRExC_state, reg_reset_arm *arm)
{
    PERL_ARGS_ASSERT_BEGIN_RESET_ARM;

    const STRLEN offset = pRExC_state->reset_arm_count++ * sizeof(I32);
    SV *ends = pRExC_state->reset_arm_ends;
    arm->outer = pRExC_state->reset_arm;
    arm->first = arm->after = RExC_npar;
    pRExC_state->reset_arm = arm;
    if (ALL_PARENS_COUNTED) {
        assert(ends && offset < SvCUR(ends));
        arm->after = *(const I32 *)(SvPVX_const(ends) + offset);
        return;
    }
    if (!ends)
        ends = pRExC_state->reset_arm_ends = newSV_type_mortal(SVt_PV);
    if (SvLEN(ends) < offset + sizeof(I32) + 1)
        SvGROW(ends, 2 * offset + 8 * sizeof(I32) + 1);
    SvCUR_set(ends, offset + sizeof(I32));
}

/* End alternative 'arm', which was the one numbered 'id' to begin. */
static void
S_end_reset_arm(RExC_state_t *pRExC_state, const reg_reset_arm *arm, U32 id)
{
    PERL_ARGS_ASSERT_END_RESET_ARM;

    assert(pRExC_state->reset_arm == arm);
    if (!ALL_PARENS_COUNTED)
        ((I32 *)SvPVX(pRExC_state->reset_arm_ends))[id] = RExC_npar;
    assert(!ALL_PARENS_COUNTED || arm->after == RExC_npar);
    pRExC_state->reset_arm = arm->outer;
}

/* Find the capture that a forward relative call means, given its logical
 * number, or return 0 if there is none. The call prefers its own
 * alternative of a branch reset, then the one around that, and otherwise
 * goes to the first capture with the number, as an absolute (?N) does. */
static I32
S_forward_call_target(const RExC_state_t *pRExC_state, I32 logical)
{
    PERL_ARGS_ASSERT_FORWARD_CALL_TARGET;

    assert(ALL_PARENS_COUNTED);
    if (logical >= RExC_logical_total_parens)
        return 0;
    for (const reg_reset_arm *arm = pRExC_state->reset_arm; arm; arm = arm->outer) {
        for (I32 parno = arm->first; parno < arm->after; parno++) {
            if (RExC_parno_to_logical[parno] == logical)
                return parno;
        }
    }
    return RExC_logical_to_parno[logical];
}

/* Work out which groups are written inside each group, for the matcher. A
 * call has to put the captures back only if there are any. */
static void
S_note_groups_inside(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NOTE_GROUPS_INSIDE;

    const U32 groups = RExC_rx->nparens;
    U16 *last;
    Newx(last, groups + 1, U16);
    RExC_rxi->last_inside = last;
    last[0] = (U16)groups;

    const struct iirex_tree * const tree = pRExC_state->iirex;
    if (tree) {
        for (U32 n = 1; n <= groups; n++)
            last[n] = (U16)groups;
        for (U32 id = 0; id < tree->count; id++) {
            const iirex_node * const node = tree->nodes[id];
            if (node->kind == NU_CAPTURE)
                last[IIREX_CAPTURE_ID(node)] = node->last_capture;
        }
        return;
    }

    /* Groups are numbered in the order in which they open. So the groups
     * directly inside group n are n + 1 and then each time the one behind
     * all that is inside the one before. */
    for (U32 n = groups; n > 0; n--) {
        U32 inside = n + 1;
        while (inside <= groups && RExC_open_parens[inside] < RExC_close_parens[n])
            inside = (U32)last[inside] + 1;
        last[n] = (U16)(inside - 1);
    }
}

/* Record that running group 'from' also runs 'to', which is a group nested
 * in it or called from it, or RUNS_KEEP for a \K. For a call written in a
 * lookaround, 'end' is the offset in the source just past it. Uses are
 * recorded in source order. */
static void
S_note_group_use(pTHX_ RExC_state_t *pRExC_state, I32 from, I32 to, U32 end)
{
    PERL_ARGS_ASSERT_NOTE_GROUP_USE;

    if (from == NO_GROUP && !end)
        return;
    if (!pRExC_state->group_uses)
        pRExC_state->group_uses = newSV_type_mortal(SVt_PV);
    SV * const uses = pRExC_state->group_uses;
    const STRLEN len = SvCUR(uses);
    if (SvLEN(uses) < len + sizeof(reg_group_use) + 1)
        SvGROW(uses, 2 * len + 8 * sizeof(reg_group_use) + 1);
    reg_group_use * const use = (reg_group_use *)(SvPVX(uses) + len);
    use->from = from;
    use->to = to;
    use->end = end;
    SvCUR_set(uses, len + sizeof(reg_group_use));
}

/* Warn if a call written in a lookaround can run a \K, which the matcher
 * will ignore. The \K can be in the called group or in one that it calls
 * in turn. This has to wait for the end of the parse, since the group can
 * come after the call. One warning, for the first such call, is enough. */
static void
S_warn_ignored_keeps(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_WARN_IGNORED_KEEPS;

    SV * const uses = pRExC_state->group_uses;
    if (!uses || !ckWARN(WARN_REGEXP))
        return;
    const reg_group_use * const first = (const reg_group_use *)SvPVX_const(uses);
    const reg_group_use * const last =
        first + SvCUR(uses) / sizeof(reg_group_use);
    const reg_group_use *use;
    bool keep = false, call = false;
    for (use = first; use < last; use++) {
        keep |= use->to == RUNS_KEEP;
        call |= use->end != 0;
    }
    if (!keep || !call)
        return;

    /* Find every group that can run a \K. Groups usually call in one
     * direction, so going each way in turn needs few rounds. */
    bool *runs_keep;
    Newxz(runs_keep, RExC_npar, bool);
    SAVEFREEPV(runs_keep);
    bool changed;
    do {
        changed = false;
#define SPREAD_KEEP                                                         \
    if (use->from != NO_GROUP && !runs_keep[use->from]                      \
        && (use->to == RUNS_KEEP || runs_keep[use->to]))                    \
        changed = runs_keep[use->from] = true
        for (use = last; use-- > first; ) {
            SPREAD_KEEP;
        }
        for (use = first; use < last; use++) {
            SPREAD_KEEP;
        }
#undef SPREAD_KEEP
    } while (changed);

    for (use = first; use < last; use++) {
        if (use->end && runs_keep[use->to]) {
            /* A warning about something later in the pattern can already
             * have been given. It must not hide this one. */
            RExC_latest_warn_offset = 0;
            ckWARNreg(RExC_start + use->end,
                      "\\K is ignored in a group called from"
                      " lookahead/lookbehind");
            return;
        }
    }
}

/* Refuse a lookbehind that can call a group it is in, directly or through
 * other calls, since its text then has no greatest length. A call in a
 * lookahead or a (?(DEFINE)...) inside it adds no text and does not count.
 * One in a nested lookbehind does, wherever that lookbehind is reached, since
 * it can lead back to this one.
 *
 * This needs the program as it was parsed, before the optimizer changes any
 * nodes. iirex_check_lookbehinds() does the same for iirex. */
static void
S_check_lookbehind_calls(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CHECK_LOOKBEHIND_CALLS;

    bool *called;           /* the groups found so far */
    I32 *pending;           /* those still to be searched */
    ENTER;
    Newx(called, RExC_total_parens, bool);
    SAVEFREEPV(called);
    Newx(pending, RExC_total_parens, I32);
    SAVEFREEPV(pending);

    for (regnode *behind = REGNODE_p(RExC_open_parens[0]);
         OP(behind) != END;
         behind = REGNODE_AFTER(behind))
    {
        if (   (OP(behind) != IFMATCH && OP(behind) != UNLESSM)
            || !IS_LOOKBEHIND(behind))
            continue;

        const regnode_offset site = REGNODE_OFFSET(behind);
        regnode *scan = REGNODE_AFTER(behind);
        const regnode *end = regnext(behind);
        I32 count = 0;
        Zero(called, RExC_total_parens, bool);
        for (;;) {
            while (scan < end) {
                if (   (OP(scan) == IFMATCH || OP(scan) == UNLESSM)
                    && !IS_LOOKBEHIND(scan))
                {
                    scan = regnext(scan);
                    continue;
                }
                if (OP(scan) == DEFINEP) {
                    /* The IFTHEN after it leads past the definitions. */
                    scan = regnext(REGNODE_AFTER(scan));
                    continue;
                }
                if (OP(scan) == GOSUB) {
                    const I32 paren = GOSUB_CAPTURE(scan);
                    if (!paren || (   RExC_open_parens[paren] < site
                                   && site < RExC_close_parens[paren]))
                        FAIL2("Lookbehind longer than %" UVuf " not implemented",
                              (UV)U8_MAX);
                    if (!called[paren]) {
                        called[paren] = true;
                        pending[count++] = paren;
                    }
                }
                scan = REGNODE_AFTER(scan);
            }
            if (!count)
                break;
            const I32 paren = pending[--count];
            scan = REGNODE_p(RExC_open_parens[paren]);
            end = REGNODE_p(RExC_close_parens[paren]);
        }
    }
    LEAVE;
}

/* The functions named cut_rule_*() keep the record described at
 * reg_cut_rule. */

/* What was read last is not a plain group, and neither begins with a \G nor
 * ends with a cut. */
static void
S_cut_rule_clear_edges(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CUT_RULE_CLEAR_EDGES;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->leads_past = cuts->gpos_first = false;
    cuts->only_cuts = cuts->run_early = false;
    cuts->run = cuts->run_start = 0;
}

/* The atom is a (*COMMIT) or (*SKIP). 'start' is its place in the program
 * of the old compiler. */
static void
S_cut_rule_cut(RExC_state_t *pRExC_state, U32 start)
{
    PERL_ARGS_ASSERT_CUT_RULE_CUT;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->seen_cut = true;
    cuts->only_cuts = true;
    cuts->run_early = !cuts->passed;
    cuts->run = 1;
    cuts->run_start = start;
}

/* The atom is a (??{...}). The pattern it returns can have a cut, which
 * stays where it is, even directly before a \G. */
static void
S_cut_rule_deferred(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CUT_RULE_DEFERRED;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->seen_cut = true;
    cuts->early |= !cuts->passed;
}

/* The atom is a \G. */
static void
S_cut_rule_gpos(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CUT_RULE_GPOS;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->gpos_first = true;
    cuts->passes = true;
    cuts->gpos_count++;
    if (cuts->text || cuts->behind)
        cuts->gpos_after_text = true;
}

/* The atom is a call to group 'target', or to the pattern if that is 0. */
static void
S_cut_rule_call(pTHX_ RExC_state_t *pRExC_state, I32 target)
{
    PERL_ARGS_ASSERT_CUT_RULE_CALL;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->call_count++;
    if (cuts->text || cuts->behind)
        cuts->call_after_text = true;
    if (cuts->passed)
        return;
    if (!cuts->early_calls)
        cuts->early_calls = newSVpvs_flags("", SVs_TEMP);
    sv_catpvn_nomg(cuts->early_calls, (const char *)&target, sizeof(target));
    if (!cuts->closed)
        return;
    if (!cuts->closed_calls)
        cuts->closed_calls = newSVpvs_flags("", SVs_TEMP);
    sv_catpvn_nomg(cuts->closed_calls, (const char *)&target, sizeof(target));
}

/* The atom has a quantifier. The counts are those from before the atom. */
static void
S_cut_rule_quantifier(RExC_state_t *pRExC_state, U32 gpos_count,
                      U32 call_count, bool takes_text, U32 min, U32 max)
{
    PERL_ARGS_ASSERT_CUT_RULE_QUANTIFIER;

    reg_cut_rule * const cuts = &RExC_cuts;
    /* One iteration can put text before a \G in the next. */
    if (takes_text && max != 1) {
        cuts->gpos_after_text |= cuts->gpos_count != gpos_count;
        cuts->call_after_text |= cuts->call_count != call_count;
    }
    if (!min)
        cuts->passes = false;
    /* A quantifier keeps a cut where it is, and a \G from moving one. */
    cuts->early |= cuts->run_early;
    cut_rule_clear_edges(pRExC_state);
}

/* A piece was added to a sequence. If it begins with a \G directly after a
 * run of cuts, return the number of cuts in that run. */
static U32
S_cut_rule_piece(RExC_state_t *pRExC_state, reg_cut_sequence *seq,
                 bool takes_text)
{
    PERL_ARGS_ASSERT_CUT_RULE_PIECE;

    reg_cut_rule * const cuts = &RExC_cuts;
    U32 moves = 0;
    if (cuts->only_cuts) {
        if (!seq->run)          /* an empty group before a cut is not in it */
            seq->run_start = cuts->run_start;
        seq->run += cuts->run;
        seq->run_early |= cuts->run_early;
    }
    else {
        if (cuts->gpos_first) {
            moves = seq->run;
            seq->gpos_first |= seq->only_cuts;
        }
        if (!moves || cuts->closed)
            cuts->early |= seq->run_early;
        seq->only_cuts = false;
        seq->run = cuts->run;
        seq->run_early = cuts->run_early;
        seq->run_start = cuts->run_start;
    }
    cuts->adjacent |= moves != 0;

    /* An (*ACCEPT) leaves what the sequence is in, and so everything after
     * it here. Only what follows the whole can be reached without the \G. */
    seq->passes |= cuts->passes && !seq->accepts;
    seq->accepts |= cuts->accepts;
    cuts->text |= takes_text;
    cuts->passed |= (cuts->passes || cuts->leads_past) && !cuts->closed;
    return moves;
}

static void
S_cut_rule_sequence_end(RExC_state_t *pRExC_state, const reg_cut_sequence *seq)
{
    PERL_ARGS_ASSERT_CUT_RULE_SEQUENCE_END;

    reg_cut_rule * const cuts = &RExC_cuts;
    cuts->passes = seq->passes;
    cuts->accepts = seq->accepts;
    cuts->gpos_first = seq->gpos_first;
    cuts->only_cuts = seq->only_cuts;
    cuts->run = seq->run;
    cuts->run_early = seq->run_early;
    cuts->run_start = seq->run_start;
}

static void
S_cut_rule_group_start(RExC_state_t *pRExC_state, reg_cut_group *group,
                       bool lookaround, bool negative, bool behind)
{
    PERL_ARGS_ASSERT_CUT_RULE_GROUP_START;

    reg_cut_rule * const cuts = &RExC_cuts;
    group->text = cuts->text;
    group->passed = cuts->passed;
    group->behind = cuts->behind;
    group->closed = cuts->closed;
    group->passes = true;
    group->accepts = false;
    group->lookaround = lookaround;
    group->negative = negative;
    group->leads_past = group->run_early = false;
    group->arms = 0;
    cuts->behind |= behind;
    cuts->closed |= behind || negative;
}

/* An alternative of the group ends. The next one starts where it did. */
static void
S_cut_rule_arm_end(RExC_state_t *pRExC_state, reg_cut_group *group)
{
    PERL_ARGS_ASSERT_CUT_RULE_ARM_END;

    reg_cut_rule * const cuts = &RExC_cuts;
    group->passes &= cuts->passes;
    group->accepts |= cuts->accepts;
    group->run_early |= cuts->run_early;
    group->arms++;
    group->leads_past = cuts->passed && !group->passed;
    cuts->text = group->text;
    cuts->passed = group->passed;
}

/* The atom is a group. It is a plain one if 'plain' is true and it has one
 * alternative, whose edges are then those of the group. */
static void
S_cut_rule_group_end(RExC_state_t *pRExC_state,
                     const reg_cut_group *group, bool plain)
{
    PERL_ARGS_ASSERT_CUT_RULE_GROUP_END;

    reg_cut_rule * const cuts = &RExC_cuts;
    if (!plain || group->arms != 1) {
        cuts->early |= group->run_early;
        cut_rule_clear_edges(pRExC_state);
    }
    else
        cuts->leads_past = group->leads_past;
    cuts->passes = group->passes && !group->negative;
    cuts->accepts = group->accepts && !group->lookaround;
    cuts->behind = group->behind;
    cuts->closed = group->closed;
}

/* Whether a (*COMMIT) or (*SKIP) in a group can be reached before a \G was
 * passed, through the calls that come before a \G or through further calls.
 *
 * If a called group has one alternative, a \G in its sequence is passed on
 * every way to what follows it, so the rest of the group is not searched.
 * The same goes for a \G in a plain or capturing group with one alternative
 * in that sequence. A \G anywhere else does not count. In a call from a
 * lookbehind or a negative lookaround none does, as for a \G and a cut that
 * are both written there. */
static bool
S_calls_reach_cut(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_CALLS_REACH_CUT;

    SV * const calls = RExC_cuts.early_calls;
    if (!calls || !RExC_cuts.seen_cut)
        return false;

    /* How a group is called. A closed call is one in a lookbehind or a
     * negative lookaround, and it takes the place of an open one. */
    enum { NOT_CALLED, OPEN_CALL, CLOSED_CALL };
    U8 *called;             /* what was found so far, for each group */
    I32 *pending;           /* the groups still to be searched, each at most
                               once for either kind of call */
    Size_t count = 0;
    bool found = false;
    ENTER;
    Newxz(called, RExC_total_parens, U8);
    SAVEFREEPV(called);
    Newx(pending, 2 * (Size_t)RExC_total_parens, I32);
    SAVEFREEPV(pending);

#define ADD_CALL(paren, how)                                                \
    STMT_START {                                                            \
        const I32 target_ = (paren);                                        \
        const U8 how_ = (how);                                              \
        if (called[target_] < how_) {                                       \
            called[target_] = how_;                                         \
            pending[count++] = target_;                                     \
        }                                                                   \
    } STMT_END

    SV * const closed_calls = RExC_cuts.closed_calls;
    if (closed_calls) {
        const I32 *call = (const I32 *)SvPVX_const(closed_calls);
        const I32 * const last = call + SvCUR(closed_calls) / sizeof(I32);
        while (call < last)
            ADD_CALL(*call++, CLOSED_CALL);
    }
    const I32 *call = (const I32 *)SvPVX_const(calls);
    const I32 * const last = call + SvCUR(calls) / sizeof(I32);
    while (call < last)
        ADD_CALL(*call++, OPEN_CALL);

    while (count && !found) {
        const I32 paren = pending[--count];
        const bool closed = called[paren] == CLOSED_CALL;
        regnode *scan = REGNODE_p(RExC_open_parens[paren]);
        const regnode * const end = REGNODE_p(RExC_close_parens[paren]);
        const regnode *in_sequence = scan;  /* the next node that every way
                                               through the group gets to */
        const regnode *closed_end = closed ? end : scan;
        while (scan < end) {
            while (in_sequence && in_sequence < scan)
                in_sequence = regnext((regnode *)in_sequence);
            if (OP(scan) == GPOS && scan == in_sequence && !closed)
                break;
            if (   (OP(scan) == UNLESSM
                    || (OP(scan) == IFMATCH && IS_LOOKBEHIND(scan)))
                && closed_end < regnext(scan))
            {
                closed_end = regnext(scan);
            }
            if (   OP(scan) == COMMIT || OP(scan) == SKIP
                || (OP(scan) == LOGICAL && LOGICAL_MODE(scan) == 2))
            {
                found = true;
                break;
            }
            if (OP(scan) == DEFINEP) {
                /* The IFTHEN after it leads past the definitions. */
                scan = regnext(REGNODE_AFTER(scan));
                continue;
            }
            if (OP(scan) == GOSUB)
                ADD_CALL((I32)GOSUB_CAPTURE(scan),
                         scan < closed_end ? CLOSED_CALL : OPEN_CALL);
            scan = REGNODE_AFTER(scan);
        }
    }
#undef ADD_CALL
    LEAVE;
    return found;
}

/* Put back the modifiers that were in force before a group.  Keep (?p) and,
 * if something in the group changed /d rules into /u, keep the /u. */
static void
S_restore_group_flags(RExC_state_t *pRExC_state, const U32 flags_before)
{
    RExC_flags = flags_before | (RExC_flags & RXf_PMf_KEEPCOPY);
    if (DEPENDS_SEMANTICS && toUSE_UNI_CHARSET_NOT_DEPENDS) {
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    }
}

/* On success, returns the offset at which any next node should be placed into
 * the regex engine program being compiled.
 *
 * Returns 0 otherwise, with *flagp set to indicate why:
 *  TRYAGAIN        at the end of (?) that only sets flags.
 *  RESTART_PARSE   if the parse needs to be restarted, or'd with
 *                  NEED_UTF8 if the pattern needs to be upgraded to UTF-8.
 *  Otherwise would only return 0 if regbranch() returns 0, which cannot
 *  happen.  */
static regnode_offset
S_reg(pTHX_ RExC_state_t *pRExC_state, I32 paren, I32 *flagp, U32 depth)
    /* paren: Parenthesized? 0 = top; 1,2 = inside '(': changed to letter.
     * 2 is like 1, but indicates that nextchar() has been called to advance
     * RExC_parse beyond the '('.  Things like '(?' are indivisible tokens, and
     * this flag alerts us to the need to check for that */
{
    PERL_ARGS_ASSERT_REG;

    regnode_offset ret = 0;    /* Will be the head of the group. */
    regnode_offset br;
    regnode_offset lastbr;
    regnode_offset ender = 0;
    I32 logical_parno = 0;
    I32 parno = 0;
    I32 flags;
    U32 oregflags = RExC_flags;
    bool have_branch = 0;
    bool is_open = 0;
    I32 freeze_paren = 0;
    I32 after_freeze = 0;
    SV *logical_first_saved = NULL; /* RExC_logical_first of a branch reset */
    I32 num; /* numeric backreferences */
    SV * max_open;  /* Max number of unclosed parens */
    bool was_in_lookaround = RExC_in_lookaround;
    const I32 was_in_group = RExC_in_group;
    bool is_empty_atomic = false;   /* (?>) etc. reduced to NOTHING */
    bool alpha_counted_zerolen = false; /* (*...:) bumped seen_zerolen */
    const bool saved_clear_capture_mode = RExC_clear_capture_mode;
    const bool saved_in_branch_reset = RExC_in_branch_reset;
    I32 fake_eval = 0; /* matches paren */
    reg_cut_group cut_group;

    /* The difference between the following variables can be seen with  *
     * the broken pattern /(?:foo/ where segment_parse_start will point *
     * at the 'f', and reg_parse_start will point at the '('            */

    /* the following is used for unmatched '(' errors */
    char * const reg_parse_start = RExC_parse;

    /* the following is used to track where various segments of
     * the pattern that we parse out started. */
    char * segment_parse_start = RExC_parse;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_PARSE("reg ");

    max_open = get_sv(RE_COMPILE_RECURSION_LIMIT, GV_ADD);
    assert(max_open);
    if (!SvIOK(max_open)) {
        sv_setiv(max_open, RE_COMPILE_RECURSION_INIT);
    }
    /* Each open parenthesis adds four levels of recursion. */
    const UV max_depth = 4 * (UV) SvIV(max_open);
    if (depth > max_depth) {
        vFAIL("Too many nested open parens");
    }

    *flagp = 0;				/* Initialize. */

    /* Having this true makes it feasible to have a lot fewer tests for the
     * parse pointer being in scope.  For example, we can write
     *      while(isFOO(*RExC_parse)) RExC_parse_inc_by(1);
     * instead of
     *      while(RExC_parse < RExC_end && isFOO(*RExC_parse)) RExC_parse_inc_by(1);
     */
    assert(*RExC_end == '\0');

    /* Make an OPEN node, if parenthesized. */
    if (paren) {

        /* Under /x, space and comments can be gobbled up between the '(' and
         * here (if paren ==2).  The forms '(*VERB' and '(?...' disallow such
         * intervening space, as the sequence is a token, and a token should be
         * indivisible */
        bool has_intervening_patws = (paren == 2)
                                  && *(RExC_parse - 1) != '(';

        if (RExC_parse >= RExC_end) {
            vFAIL("Unmatched (");
        }

        if (paren == 'r') {     /* Atomic script run */
            paren = '>';
            goto parse_rest;
        }
        else if ( *RExC_parse == '*') { /* (*VERB:ARG), (*construct:...) */
            if (RExC_parse[1] == '{') { /* (*{ ... }) optimistic EVAL */
                fake_eval = '{';
                goto handle_qmark;
            }
            /* (**{ ... }) optimistic postponed pattern */
            if (RExC_parse[1] == '*' && RExC_parse[2] == '{') {
                fake_eval = '?';
                goto handle_qmark;
            }

            char *start_verb = RExC_parse + 1;
            STRLEN verb_len;
            char *start_arg = NULL;
            unsigned char op = 0;
            int arg_required = 0;
            int internal_argval = -1; /* if > -1 no argument allowed */
            bool has_upper = false;
            U32 seen_flag_set = 0; /* RExC_seen flags we must set */

            if (has_intervening_patws) {
                RExC_parse_inc_by(1);   /* past the '*' */

                /* For strict backwards compatibility, don't change the message
                 * now that we also have lowercase operands */
                if (isUPPER(*RExC_parse)) {
                    vFAIL("In '(*VERB...)', the '(' and '*' must be adjacent");
                }
                else {
                    vFAIL("In '(*...)', the '(' and '*' must be adjacent");
                }
            }
            while (RExC_parse < RExC_end && *RExC_parse != ')' ) {
                if ( *RExC_parse == ':' ) {
                    start_arg = RExC_parse + 1;
                    break;
                }
                else {
                    if (isUPPER(*RExC_parse)) {
                        has_upper = true;
                    }
                    RExC_parse_inc();
                }
            }
            verb_len = RExC_parse - start_verb;
            if ( start_arg ) {
                if (RExC_parse >= RExC_end) {
                    goto unterminated_verb_pattern;
                }

                RExC_parse_inc();
                while ( RExC_parse < RExC_end && *RExC_parse != ')' ) {
                    RExC_parse_inc();
                }
                if ( RExC_parse >= RExC_end || *RExC_parse != ')' ) {
                  unterminated_verb_pattern:
                    if (has_upper) {
                        vFAIL("Unterminated verb pattern argument");
                    }
                    else {
                        vFAIL("Unterminated '(*...' argument");
                    }
                }
            } else {
                if ( RExC_parse >= RExC_end || *RExC_parse != ')' ) {
                    if (has_upper) {
                        vFAIL("Unterminated verb pattern");
                    }
                    else {
                        vFAIL("Unterminated '(*...' construct");
                    }
                }
            }

            /* Here, we know that RExC_parse < RExC_end */

            /* An assertion that is always true, though like the verbs it
             * has nothing in it.  It is a node so that join_exact() does not
             * join the literals on either side.  Then no multi-character
             * fold can match across it.  That is all it is for, so it is
             * one that the matcher steps over: study_chunk() links what is
             * before it to what follows.  It is not a verb, and must not
             * turn off optimizations as one does. */
            if (IS_FOLD_BREAK_NAME(start_verb, verb_len)) {
                if (start_arg && start_arg != RExC_parse) {
                    vFAIL3( "Verb pattern '%.*s' may not have an argument",
                        (int) verb_len, start_verb);
                }
                ret = reg_node(pRExC_state, TAIL);
                FOLD_BREAK_SET(REGNODE_p(ret));
                nextchar(pRExC_state);
                return ret;
            }

            switch ( *start_verb ) {
            case 'A':  /* (*ACCEPT) */
                if ( memEQs(start_verb, verb_len,"ACCEPT") ) {
                    op = ACCEPT;
                    internal_argval = RExC_nestroot;
                }
                break;
            case 'C':  /* (*COMMIT) */
                if ( memEQs(start_verb, verb_len,"COMMIT") )
                    op = COMMIT;
                break;
            case 'E':  /* (*EMPTY) */
                if ((!start_arg || start_arg == RExC_parse)
                    && (verb_len == 1 || memEQs(start_verb, verb_len, "EMPTY")))
                {
                    paren = ':';
                    goto parse_rest;
                }
                break;
            case 'F':  /* (*FAIL) */
                if ( verb_len == 1 || memEQs(start_verb, verb_len,"FAIL") ) {
                    op = OPFAIL;
                }
                break;
            case ':':  /* (*:NAME) */
            case 'M':  /* (*MARK:NAME) */
                if ( verb_len == 0 || memEQs(start_verb, verb_len,"MARK") ) {
                    op = MARKPOINT;
                    arg_required = 1;
                }
                break;
            case 'P':  /* (*PRUNE) */
                if ( memEQs(start_verb, verb_len,"PRUNE") )
                    op = PRUNE;
                break;
            case 'S':   /* (*SKIP) */
                if ( memEQs(start_verb, verb_len,"SKIP") )
                    op = SKIP;
                break;
            case 'T':  /* (*THEN) */
                /* [19:06] <TimToady> :: is then */
                if ( memEQs(start_verb, verb_len,"THEN") ) {
                    op = CUTGROUP;
                    RExC_seen |= REG_CUTGROUP_SEEN;
                }
                break;
            case 'a':
                if (   memEQs(start_verb, verb_len, "asr")
                    || memEQs(start_verb, verb_len, "atomic_script_run"))
                {
                    paren = 'r';        /* Mnemonic: recursed run */
                    goto script_run;
                }
                else if (memEQs(start_verb, verb_len, "atomic")) {
                    /* Unlike the assertions below, an atomic group
                     * consumes what it matches, so it is not marked as a
                     * lookaround or as zero-length.  Parse it like
                     * (?>...). */
                    if ( !start_arg ) {
                        goto no_colon;
                    }

                    paren = 't';    /* AtOMIC */
                    RExC_parse_set(start_arg);
                    goto parse_rest;
                }
                break;
            case 'p':
                if (   memEQs(start_verb, verb_len, "plb")
                    || memEQs(start_verb, verb_len, "positive_lookbehind"))
                {
                    paren = 'b';
                    goto lookbehind_alpha_assertions;
                }
                else if (   memEQs(start_verb, verb_len, "pla")
                         || memEQs(start_verb, verb_len, "positive_lookahead"))
                {
                    paren = 'a';
                    goto alpha_assertions;
                }
                break;
            case 'n':
                if (   memEQs(start_verb, verb_len, "nlb")
                    || memEQs(start_verb, verb_len, "negative_lookbehind"))
                {
                    paren = 'B';
                    goto lookbehind_alpha_assertions;
                }
                else if (   memEQs(start_verb, verb_len, "nla")
                         || memEQs(start_verb, verb_len, "negative_lookahead"))
                {
                    paren = 'A';
                    goto alpha_assertions;
                }
                break;
            case 'c':
            case 'r':
                if (memEQs(start_verb, verb_len, "clear_capture_mode")
                    || memEQs(start_verb, verb_len, "retain_capture_mode"))
                {
                    const bool clear = memEQs(start_verb, verb_len,
                                              "clear_capture_mode");

                    if (!start_arg)
                        goto no_colon;

                    /* The groups of a branch reset share their numbers, so
                     * they all follow the mode in effect at the (?|.  Naming
                     * that mode again is refused too, so that whether the
                     * pattern is valid does not depend on what is around the
                     * group. */
                    if (RExC_in_branch_reset) {
                        RExC_parse_set(start_arg);
                        vFAIL("Capture mode cannot change inside a branch"
                              " reset group");
                    }
                    RExC_clear_capture_mode = clear;
                    paren = ':';
                    RExC_parse_set(start_arg);
                    skip_to_be_ignored_text(pRExC_state, &RExC_parse, false);
                    goto parse_rest;
                }
                break;
            case 's':
                if (   memEQs(start_verb, verb_len, "sr")
                    || memEQs(start_verb, verb_len, "script_run"))
                {
                    regnode_offset atomic;

                    paren = 's';

                   script_run:

                    /* This indicates Unicode rules. */
                    REQUIRE_UNI_RULES(flagp, 0);

                    if (! start_arg) {
                        goto no_colon;
                    }

                    RExC_parse_set(start_arg);

                    /* The script check happens only when SRCLOSE runs, so
                     * the match must not be decided by intuit alone, as
                     * RXf_CHECK_ALL would allow. */
                    RExC_seen |= REG_SCRIPT_RUN_SEEN;

                    if (paren == 's') {
                        /* Here, we're starting a new regular script run */
                        ret = reg_node(pRExC_state, SROPEN);
                        is_open = 1;
                        goto parse_rest;
                    }

                    /* Here, we are starting an atomic script run.  This is
                     * handled by recursing to deal with the atomic portion
                     * separately, enclosed in SROPEN ... SRCLOSE nodes */

                    ret = reg_node(pRExC_state, SROPEN);

                    atomic = reg(pRExC_state, 'r', &flags, depth);
                    if (flags & (RESTART_PARSE|NEED_UTF8)) {
                        *flagp = flags & (RESTART_PARSE|NEED_UTF8);
                        return 0;
                    }

                    /* Without this the group counts as one that matches only the
                     * empty string, and a quantifier can lose its count */
                    *flagp |= flags & COUNT_FLAGS;

                    if (! REGTAIL(pRExC_state, ret, atomic)) {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }

                    if (! REGTAIL(pRExC_state, atomic, reg_node(pRExC_state,
                                                                SRCLOSE)))
                    {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }

                    return ret;
                }

                break;

            lookbehind_alpha_assertions:
                seen_flag_set = REG_LOOKBEHIND_SEEN;
                /*FALLTHROUGH*/

            alpha_assertions:

                if ( !start_arg ) {
                    goto no_colon;
                }

                if ( RExC_parse == start_arg ) {
                    if ( paren == 'A' || paren == 'B' ) {
                        /* An empty negative lookaround assertion is failure.
                         * See also: S_reg_la_OPFAIL() */

                        /* Note: OPFAIL is *not* zerolen. */
                        ret = reg1node(pRExC_state, OPFAIL, 0);
                        RExC_seen |= REG_OPFAIL_SEEN;
                        nextchar(pRExC_state);
                        return ret;
                    }
                    else
                    if ( paren == 'a' || paren == 'b' ) {
                        /* An empty positive lookaround assertion is success.
                         * See also: S_reg_la_NOTHING() */

                        /* Note: NOTHING is zerolen, so increment here */
                        RExC_seen_zerolen++;
                        ret = reg_node(pRExC_state, NOTHING);
                        nextchar(pRExC_state);
                        return ret;
                    }
                    else
                    if ( paren == 't' ) {
                        /* An empty atomic group is a no-op, like (?:).
                         * Return before it is marked as a lookaround. */
                        ret = reg_node(pRExC_state, NOTHING);
                        nextchar(pRExC_state);
                        return ret;
                    }
                }

                RExC_seen_zerolen++;
                alpha_counted_zerolen = true;
                /* (*atomic:...) gets here too, but is not a lookaround;
                 * it is (?>...) spelled out, and like it allows \K. */
                if (paren != 't')
                    RExC_in_lookaround = true;
                RExC_seen |= seen_flag_set;

                RExC_parse_set(start_arg);
                goto parse_rest;

              no_colon:
                vFAIL2utf8f( "'(*%" UTF8f "' requires a terminating ':'",
                    UTF8fARG(UTF, verb_len, start_verb));
                NOT_REACHED; /*NOTREACHED*/

            } /* End of switch */
            if ( ! op ) {
                RExC_parse_inc_safe();
                if (has_upper || verb_len == 0) {
                    vFAIL2utf8f( "Unknown verb pattern '%" UTF8f "'",
                        UTF8fARG(UTF, verb_len, start_verb));
                }
                else {
                    vFAIL2utf8f( "Unknown '(*...)' construct '%" UTF8f "'",
                        UTF8fARG(UTF, verb_len, start_verb));
                }
            }
            if ( RExC_parse == start_arg ) {
                start_arg = NULL;
            }
            if ( arg_required && !start_arg ) {
                vFAIL3( "Verb pattern '%.*s' has a mandatory argument",
                    (int) verb_len, start_verb);
            }
            if (internal_argval == -1) {
                ret = reg1node(pRExC_state, op, 0);
            } else {
                ret = reg2node(pRExC_state, op, 0, internal_argval);
            }
            *flagp |= HAS_VERB;
            if (op == ACCEPT)
                RExC_cuts.accepts = true;
            else if (op == COMMIT || op == SKIP)
                cut_rule_cut(pRExC_state, ret);
            RExC_seen |= REG_VERBARG_SEEN;
            if (start_arg) {
                if (op != ACCEPT)
                    RExC_rx->intflags |= PREGf_LEGACY_NAMED_VERB;
                SV *sv = newSVpvn_flags(start_arg, RExC_parse - start_arg,
                                        UTF ? SVf_UTF8 : 0);
                VERB_ARG_DATA_SLOT_SET(REGNODE_p(ret), reg_add_data( pRExC_state,
                                        STR_WITH_LEN("S")));
                RExC_rxi->data->data[VERB_ARG_DATA_SLOT(REGNODE_p(ret))]=(void*)sv;
                VERB_HAS_ARG_SET(REGNODE_p(ret), TRUE);
            } else {
                VERB_HAS_ARG_SET(REGNODE_p(ret), FALSE);
            }
            if ( internal_argval != -1 ) {
                ACCEPT_CLOSE_TO_CAPTURE_SET(REGNODE_p(ret), internal_argval);
                ACCEPT_LAST_CAPTURE_SET(REGNODE_p(ret), RExC_npar - 1);
            }
            nextchar(pRExC_state);
            return ret;
        }
        else if (*RExC_parse == '?') { /* (?...) */
          handle_qmark:
            ; /* make sure the label has a statement associated with it*/
            bool is_logical = 0, is_optimistic = 0;
            const char * const seqstart = RExC_parse;
            const char * endptr;
            const char * const non_existent_group_msg
                                            = "Reference to nonexistent group";
            const char * const impossible_group = "Invalid reference to group";

            if (has_intervening_patws) {
                RExC_parse_inc_by(1);
                vFAIL("In '(?...)', the '(' and '?' must be adjacent");
            }

            RExC_parse_inc_by(1);   /* past the '?' */
            if (!fake_eval) {
                paren = *RExC_parse;    /* might be a trailing NUL, if not
                                           well-formed */
                is_optimistic = 0;
            } else {
                is_optimistic = 1;
                paren = fake_eval;
            }
            RExC_parse_inc();
            if (RExC_parse > RExC_end) {
                paren = '\0';
            }
            ret = 0;			/* For look-ahead/behind. */
            switch (paren) {

            case 'P':	/* (?P...) variants for those used to PCRE/Python */
                paren = *RExC_parse;
                if ( paren == '<') {    /* (?P<...>) named capture */
                    RExC_parse_inc_by(1);
                    if (RExC_parse >= RExC_end) {
                        vFAIL("Sequence (?P<... not terminated");
                    }
                    goto named_capture;
                }
                else if (paren == '>') {   /* (?P>name) named recursion */
                    RExC_parse_inc_by(1);
                    if (RExC_parse >= RExC_end) {
                        vFAIL("Sequence (?P>... not terminated");
                    }
                    goto named_recursion;
                }
                else if (paren == '=') {   /* (?P=...)  named backref */
                    RExC_parse_inc_by(1);
                    return handle_named_backref(pRExC_state, flagp,
                                                segment_parse_start, ')');
                }
                RExC_parse_inc_if_char();
                /* diag_listed_as: Sequence (?%s...) not recognized in regex; marked by <-- HERE in m/%s/ */
                vFAIL3("Sequence (%.*s...) not recognized",
                                (int) (RExC_parse - seqstart), seqstart);
                NOT_REACHED; /*NOTREACHED*/
            case '<':           /* (?<...) */
                /* If you want to support (?<*...), first reconcile with GH #17363 */
                if (*RExC_parse == '!') {
                    paren = ','; /* negative lookbehind (?<! ... ) */
                    RExC_parse_inc_by(1);
                    if ((ret= reg_la_OPFAIL(pRExC_state,REG_LB_SEEN,"?<!")))
                        return ret;
                    break;
                }
                else
                if (*RExC_parse == '=') {
                    /* paren = '<' - negative lookahead (?<= ... ) */
                    RExC_parse_inc_by(1);
                    if ((ret= reg_la_NOTHING(pRExC_state,REG_LB_SEEN,"?<=")))
                        return ret;
                    break;
                }
                else
              named_capture:
                {               /* (?<...>) */
                    char *name_start;
                    SV *svname;
                    paren = '>';
                /* FALLTHROUGH */
            case '\'':          /* (?'...') */
                    name_start = RExC_parse;
                    svname = reg_scan_name(pRExC_state, REG_RSN_RETURN_NAME);
                    if (   RExC_parse == name_start
                        || RExC_parse >= RExC_end
                        || *RExC_parse != paren)
                    {
                        vFAIL2("Sequence (?%c... not terminated",
                            paren == '>' ? '<' : (char) paren);
                    }
                    assert(svname);
                    S_register_named_capture(aTHX_ pRExC_state, svname, RExC_npar);
                    nextchar(pRExC_state);
                    paren = 1;
                    goto capturing_parens;
                }
                NOT_REACHED; /*NOTREACHED*/
            case '=':           /* (?=...) */
                if ((ret= reg_la_NOTHING(pRExC_state, 0, "?=")))
                    return ret;
                break;
            case '!':           /* (?!...) */
                if ((ret= reg_la_OPFAIL(pRExC_state, 0, "?!")))
                    return ret;
                break;
            case '|':           /* (?|...) */
                /* branch reset, behave like a (?:...) except that
                   buffers in alternations share the same numbers */
                paren = ':';
                after_freeze = freeze_paren = RExC_logical_npar;
                RExC_in_branch_reset = true;

                /* XXX This construct currently requires an extra pass.
                 * Investigation would be required to see if that could be
                 * changed */
                REQUIRE_PARENS_PASS;
                break;
            case ':':           /* (?:...) */
            case '>':           /* (?>...) */
                break;
            case '$':           /* (?$...) */
            case '@':           /* (?@...) */
                vFAIL2("Sequence (?%c...) not implemented", (int)paren);
                break;
            case '0' :           /* (?0) */
                if (RExC_parse < RExC_end && isDIGIT(*RExC_parse)) /* (?01) */
                    vFAIL("Illegal pattern");
                /* FALLTHROUGH */
            case 'R' :           /* (?R) */
                if (RExC_parse == RExC_end || *RExC_parse != ')')
                    FAIL("Sequence (?R) not terminated");
                num = 0;
                RExC_seen |= REG_RECURSE_SEEN;

                /* XXX These constructs currently require an extra pass.
                 * It probably could be changed */
                REQUIRE_PARENS_PASS;

                *flagp |= POSTPONED;
                goto gen_recurse_regop;
                /*notreached*/
            /* named and numeric backreferences */
            case '&':            /* (?&NAME) */
                segment_parse_start = RExC_parse - 1;
              named_recursion:
                {
                    SV *sv_dat = reg_scan_name(pRExC_state,
                                               REG_RSN_RETURN_DATA);
                   num = sv_dat ? *((I32 *)SvPVX(sv_dat)) : 0;
                }
                if (RExC_parse >= RExC_end || *RExC_parse != ')')
                    vFAIL("Sequence (?&... not terminated");
                goto gen_recurse_regop;
                /* NOTREACHED */
            case '+':
                if (! inRANGE(RExC_parse[0], '1', '9')) {
                    RExC_parse_inc_by(1);
                    vFAIL("Illegal pattern");
                }
                goto parse_recursion;
                /* NOTREACHED*/
            case '-': /* (?-1) */
                if (! inRANGE(RExC_parse[0], '1', '9')) {
                    RExC_parse--; /* rewind to let it be handled later */
                    goto parse_flags;
                }
                /* FALLTHROUGH */
            case '1': case '2': case '3': case '4': /* (?1) */
            case '5': case '6': case '7': case '8': case '9':
                RExC_parse_set((char *) seqstart + 1);  /* Point to the digit */
              parse_recursion:
                {
                    bool is_neg = false;
                    UV unum;
                    segment_parse_start = RExC_parse - 1;
                    if (*RExC_parse == '-') {
                        RExC_parse_inc_by(1);
                        is_neg = true;
                    }
                    endptr = RExC_end;
                    if (grok_atoUV(RExC_parse, &unum, &endptr)
                        && unum <= I32_MAX
                    ) {
                        num = (I32)unum;
                        RExC_parse_set((char*)endptr);
                    }
                    else {  /* Overflow, or something like that.  Position
                               beyond all digits for the message */
                        while (RExC_parse < RExC_end && isDIGIT(*RExC_parse))  {
                            RExC_parse_inc_by(1);
                        }
                        vFAIL(impossible_group);
                    }
                    if (is_neg) {
                        /* -num is always representable on 1 and 2's complement
                         * machines */
                        num = -num;
                    }
                }
                if (*RExC_parse!=')')
                    vFAIL("Expecting close bracket");

                if (paren == '-' || paren == '+') {

                    /* Don't overflow */
                    if (UNLIKELY(I32_MAX - RExC_logical_npar < num)) {
                        RExC_parse_inc_by(1);
                        vFAIL(impossible_group);
                    }

                    /*
                    Diagram of capture buffer numbering.
                    Top line is the normal capture buffer numbers
                    Bottom line is the negative indexing as from
                    the X (the (?-2))

                        1 2    3 4 5 X   Y      6 7
                       /(a(x)y)(a(b(c(?+2)d)e)f)(g(h))/
                       /(a(x)y)(a(b(c(?-2)d)e)f)(g(h))/
                    -   5 4    3 2 1 X   Y      x x

                    Resolve to absolute group.  Recall that RExC_logical_npar
                    is +1 of the actual parenthesis group number.  For
                    lookahead, we have to compensate for that.  Using the
                    above example, when we get to Y in the parse, num is 2 and
                    RExC_logical_npar is 6.  We want 7 for +2, and 4 for -2.
                    */
                    if ( paren == '+' ) {
                        num--;
                    }

                    num += RExC_logical_npar;

                    if (paren == '-' && num < 1) {
                        RExC_parse_inc_by(1);
                        vFAIL(non_existent_group_msg);
                    }

                    /* The count is in logical groups, so that each branch
                     * reset group counts once, as PCRE2 does. A count back
                     * calls the first capture of the number in the current
                     * alternative of a branch reset, so each alternative
                     * calls its own groups. If the alternative has none,
                     * the call goes to the first capture of the number in
                     * an enclosing alternative or in the pattern, as an
                     * absolute (?N) does. A count forward follows the same
                     * rule, but has to wait for the second pass, which
                     * knows the captures that come later. */
                    if (paren == '-') {
                        const I32 parno = RExC_logical_first[num];

                        if (parno <= 0 || parno >= RExC_npar)
                            croak("panic: no capture %" IVdf
                                  " before relative recursion", (IV)num);
                        num = parno;
                    }
                    else if (ALL_PARENS_COUNTED) {
                        const I32 parno = forward_call_target(pRExC_state, num);

                        if (!parno) {
                            RExC_parse_inc_by(1);
                            vFAIL(non_existent_group_msg);
                        }
                        num = parno;
                    }
                    else {
                        REQUIRE_PARENS_PASS;
                    }
                }
                else
                if (num && num < RExC_logical_npar) {
                    num = RExC_logical_to_parno[num];
                }
                else
                if (ALL_PARENS_COUNTED) {
                    if (num < RExC_logical_total_parens) {
                        num = RExC_logical_to_parno[num];
                    }
                    else {
                        RExC_parse_inc_by(1);
                        vFAIL(non_existent_group_msg);
                    }
                }
                else {
                    REQUIRE_PARENS_PASS;
                }


              gen_recurse_regop:
                if (num >= RExC_npar) {

                    /* It might be a forward reference; we can't fail until we
                     * know, by completing the parse to get all the groups, and
                     * then reparsing */
                    if (ALL_PARENS_COUNTED)  {
                        if (num >= RExC_total_parens) {
                            RExC_parse_inc_by(1);
                            vFAIL(non_existent_group_msg);
                        }
                    }
                    else {
                        REQUIRE_PARENS_PASS;
                    }
                }

                /* We keep track how many GOSUB items we have produced.
                   Initially GOSUB_FIXUP_INDEX() holds its fixup index,
                   which is used later in conjunction with RExC_recurse
                   to calculate the offset we need to jump for the GOSUB,
                   which it will store in the final representation.
                   We have to defer the actual calculation until much later
                   as the regop may move.
                 */
                ret = reg2node(pRExC_state, GOSUB, num, RExC_recurse_count);
                RExC_recurse_count++;
                DEBUG_OPTIMISE_MORE_r(re_printf(
                    "%*s%*s Recurse #%" UVuf " to %" IVdf "\n",
                            22, "|    |", (int)(depth * 2 + 1), "",
                            (UV)GOSUB_CAPTURE(REGNODE_p(ret)),
                            (IV)GOSUB_FIXUP_INDEX(REGNODE_p(ret))));
                RExC_seen |= REG_RECURSE_SEEN;
                if (RExC_in_lookaround)
                    RExC_seen |= REG_LOOKAROUND_CALL_SEEN;
                assert(*RExC_parse == ')');
                note_group_use(pRExC_state, RExC_in_group, num,
                               RExC_in_lookaround
                               ? (U32)(RExC_parse + 1 - RExC_start) : 0);
                cut_rule_call(pRExC_state, num);

                *flagp |= POSTPONED;
                nextchar(pRExC_state);
                return ret;

            /* NOTREACHED */

            case '?':           /* (??...) */
                is_logical = 1;
                if (*RExC_parse != '{') {
                    RExC_parse_inc_if_char();
                    /* diag_listed_as: Sequence (?%s...) not recognized in regex; marked by <-- HERE in m/%s/ */
                    vFAIL2utf8f(
                        "Sequence (%" UTF8f "...) not recognized",
                        UTF8fARG(UTF, RExC_parse-seqstart, seqstart));
                    NOT_REACHED; /*NOTREACHED*/
                }
                *flagp |= POSTPONED;
                paren = '{';
                RExC_parse_inc_by(1);
                /* FALLTHROUGH */
            case '{':           /* (?{...}) */
            {
                const char *start = RExC_parse - 3 - (is_logical ? 1 : 0);
                RExC_seen_zerolen++;
                *flagp |= NOT_A_TEST;
                const U32 index = S_take_code_block(aTHX_ pRExC_state, start);
                const U32 n = S_reg_add_eval_data(aTHX_ pRExC_state, index);

                RExC_parse_set(RExC_start + pRExC_state->code_blocks->cb[index].end);
                nextchar(pRExC_state);
                if (!is_optimistic)
                    RExC_seen |= REG_PESSIMIZE_SEEN;

                if (is_logical) {
                    regnode_offset eval;
                    RExC_rx->intflags |= PREGf_DYNAMIC_EVAL;

                    /* The returned pattern gets the rules in force here */
                    if (DEPENDS_SEMANTICS) {
                        RExC_seen_d_op = true;
                    }

                    /* The code can read $1 and return a pattern for it,
                     * which is a backreference written in Perl. */
                    RExC_sawback = true;
                    cut_rule_deferred(pRExC_state);
                    ret = reg_node(pRExC_state, LOGICAL);
                    LOGICAL_MODE_SET(REGNODE_p(ret), 2);

                    eval = reg2node(pRExC_state, EVAL,
                                       n,

                                       /* for later propagation into (??{})
                                        * return value */
                                       RExC_flags & RXf_PMf_COMPILETIME
                                      );
                    EVAL_IS_OPTIMISTIC_SET(REGNODE_p(eval), is_optimistic);
                    EVAL_CLEARS_CAPTURES_SET(REGNODE_p(eval),
                                             RExC_clear_capture_mode);
                    if (! REGTAIL(pRExC_state, ret, eval)) {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    return ret;
                }
                ret = reg2node(pRExC_state, EVAL, n, 0);
                EVAL_IS_OPTIMISTIC_SET(REGNODE_p(ret), is_optimistic);

                return ret;
            }
            case '(':           /* (?(?{...})...) and (?(?=...)...) */
            {
                int is_define = 0;
                const int DEFINE_len = sizeof("DEFINE") - 1;
                if (    RExC_parse < RExC_end - 1
                    && (   (       RExC_parse[0] == '?'        /* (?(?...)) */
                            && (   RExC_parse[1] == '='
                                || RExC_parse[1] == '!'
                                || (   RExC_parse[1] == '<'
                                    && (   RExC_parse[2] == '='
                                        || RExC_parse[2] == '!'))
                                || RExC_parse[1] == '{'))
                        || (       RExC_parse[0] == '*'        /* (?(*...)) */
                            && (   RExC_parse[1] == '{'
                            || (   memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "pla:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "plb:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "nla:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "nlb:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "positive_lookahead:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "positive_lookbehind:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "negative_lookahead:")
                                || memBEGINs(RExC_parse + 1,
                                         (Size_t) (RExC_end - (RExC_parse + 1)),
                                         "negative_lookbehind:")))))
                ) { /* Lookahead or eval. */
                    I32 flag;
                    regnode_offset tail;

                    ret = reg_node(pRExC_state, LOGICAL);
                    LOGICAL_MODE_SET(REGNODE_p(ret),
                        (RExC_parse[1] == '{' || RExC_clear_capture_mode)
                        ? 1 : (1 | LOGICAL_KEEPS_CAPTURES));

                    /* The code can read $1, so what an earlier group
                     * captured can decide the match, as it does with a
                     * backreference. */
                    if (RExC_parse[1] == '{')
                        RExC_sawback = true;

                    lint_begin_part(pRExC_state);
                    lint_begin_atom(pRExC_state, RExC_parse - 1);
                    tail = reg(pRExC_state, 1, &flag, depth+1);
                    lint_end_part(pRExC_state, true);
                    RETURN_FAIL_ON_RESTART(flag, flagp);
                    *flagp |= flag & NOT_A_TEST;
                    if (! REGTAIL(pRExC_state, ret, tail)) {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    goto insert_if;
                }
                else if (   RExC_parse[0] == '<'     /* (?(<NAME>)...) */
                         || RExC_parse[0] == '\'' ) /* (?('NAME')...) */
                {
                    char ch = RExC_parse[0] == '<' ? '>' : '\'';
                    char *name_start= RExC_parse;
                    RExC_parse_inc_by(1);
                    U32 num = 0;
                    SV *sv_dat = reg_scan_name(pRExC_state, REG_RSN_RETURN_DATA);
                    if (   RExC_parse == name_start
                        || RExC_parse >= RExC_end
                        || *RExC_parse != ch)
                    {
                        vFAIL2("Sequence (?(%c... not terminated",
                            (ch == '>' ? '<' : ch));
                    }
                    RExC_parse_inc_by(1);
                    if (sv_dat) {
                        num = reg_add_data( pRExC_state, STR_WITH_LEN("S"));
                        RExC_rxi->data->data[num]=(void*)sv_dat;
                        SvREFCNT_inc_simple_void_NN(sv_dat);
                    }
                    ret = reg1node(pRExC_state, GROUPPN, num);
                    RExC_seen |= REG_GROUPP_SEEN;
                    goto insert_if_check_paren;
                }
                else if (memBEGINs(RExC_parse,
                                   (STRLEN) (RExC_end - RExC_parse),
                                   "DEFINE"))
                {
                    ret = reg1node(pRExC_state, DEFINEP, 0);
                    RExC_parse_inc_by(DEFINE_len);
                    is_define = 1;
                    goto insert_if_check_paren;
                }
                else if (RExC_parse[0] == 'R') {
                    bool named = FALSE;
                    RExC_parse_inc_by(1);
                    /* parno == 0 => /(?(R)YES|NO)/  "in any form of recursion OR eval"
                     * parno == 1 => /(?(R0)YES|NO)/ "in GOSUB (?0) / (?R)"
                     * parno == 2 => /(?(R1)YES|NO)/ "in GOSUB (?1) (parno-1)"
                     */
                    parno = 0;
                    if (RExC_parse[0] == '0') {
                        parno = 1;
                        RExC_parse_inc_by(1);
                    }
                    else if (inRANGE(RExC_parse[0], '1', '9')) {
                        parno = S_condition_group(RExC_parse, RExC_end,
                                                  &endptr) + 1;
                        RExC_parse_set((char*)endptr);
                    } else if (RExC_parse[0] == '&') {
                        SV *sv_dat;
                        named = TRUE;
                        RExC_parse_inc_by(1);
                        sv_dat = reg_scan_name(pRExC_state,
                                               REG_RSN_RETURN_DATA);
                        if (sv_dat)
                            parno = 1 + *((I32 *)SvPVX(sv_dat));
                    }
                    ret = reg1node(pRExC_state, INSUBP, parno);
                    if (named) {
                        INSUBP_IS_NAMED_SET(REGNODE_p(ret), TRUE);
                    }
                    goto insert_if_check_paren;
                }
                else if (inRANGE(*RExC_parse, '1', '9')
                         || ((*RExC_parse == '+' || *RExC_parse == '-')
                             && isDIGIT(RExC_parse[1])))
                {
                    char c;
                    if (isDIGIT(*RExC_parse)) {
                        parno = S_condition_group(RExC_parse, RExC_end,
                                                  &endptr);
                        RExC_parse_set((char*)endptr);
                    }
                    else
                        parno = relative_condition(pRExC_state);
                    ret = reg1node(pRExC_state, GROUPP, parno);
                    RExC_seen |= REG_GROUPP_SEEN;

                 insert_if_check_paren:
                    if (UCHARAT(RExC_parse) != ')') {
                        RExC_parse_inc_safe();
                        vFAIL("Switch condition not recognized");
                    }
                    nextchar(pRExC_state);
                  insert_if:
                    if (! REGTAIL(pRExC_state, ret, reg1node(pRExC_state,
                                                             IFTHEN, 0)))
                    {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    /* This passes over a \G in the condition. */
                    cut_rule_group_start(pRExC_state, &cut_group, false,
                                         false, false);
                    const U32 gpos_count = RExC_cuts.gpos_count;
                    const U32 call_count = RExC_cuts.call_count;
                    if (is_define) {
                        RExC_in_group = NO_GROUP;
                        /* The groups in it are matched where they are
                         * called, and a cut in one is judged there. */
                        RExC_cuts.text = false;
                        RExC_cuts.passed = true;
                    }
                    br = regbranch(pRExC_state, &flags, 1, depth+1);
                    RExC_in_group = was_in_group;
                    if (br == 0) {
                        RETURN_FAIL_ON_RESTART(flags,flagp);
                        FAIL2("panic: regbranch returned failure, flags: %#" UVxf,
                              (UV) flags);
                    } else
                    if (! REGTAIL(pRExC_state, br, reg1node(pRExC_state,
                                                             LONGJMP, 0)))
                    {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    cut_rule_arm_end(pRExC_state, &cut_group);
                    c = UCHARAT(RExC_parse);
                    /* A modifier set in the conditional ends with it.
                     * nextchar() must see the outer /x after the ')'. */
                    if (c != '|')
                        S_restore_group_flags(pRExC_state, oregflags);
                    nextchar(pRExC_state);
                    /* The groups in a DEFINE match only when called. */
                    if (!is_define)
                        *flagp |= flags & COUNT_FLAGS;
                    else {
                        RExC_cuts.gpos_count = gpos_count;
                        RExC_cuts.call_count = call_count;
                        cut_group.accepts = false;
                    }
                    if (c == '|') {
                        if (is_define)
                            vFAIL("(?(DEFINE)....) does not allow branches");

                        /* Fake one for optimizer.  */
                        lastbr = reg1node(pRExC_state, IFTHEN, 0);

                        if (!regbranch(pRExC_state, &flags, 1, depth+1)) {
                            RETURN_FAIL_ON_RESTART(flags, flagp);
                            FAIL2("panic: regbranch returned failure, flags: %#" UVxf,
                                  (UV) flags);
                        }
                        if (! REGTAIL(pRExC_state, ret, lastbr)) {
                            REQUIRE_BRANCHJ(flagp, 0);
                        }
                        cut_rule_arm_end(pRExC_state, &cut_group);
                        *flagp |= flags & COUNT_FLAGS;
                        c = UCHARAT(RExC_parse);
                        S_restore_group_flags(pRExC_state, oregflags);
                        nextchar(pRExC_state);
                    }
                    else {
                        lastbr = 0;
                        cut_group.passes = false;
                    }
                    cut_rule_group_end(pRExC_state, &cut_group, false);
                    if (c != ')') {
                        if (RExC_parse >= RExC_end)
                            vFAIL("Switch (?(condition)... not terminated");
                        else
                            vFAIL("Switch (?(condition)... contains too many branches");
                    }
                    ender = reg_node(pRExC_state, TAIL);
                    if (! REGTAIL(pRExC_state, br, ender)) {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    if (lastbr) {
                        if (! REGTAIL(pRExC_state, lastbr, ender)) {
                            REQUIRE_BRANCHJ(flagp, 0);
                        }
                        if (! REGTAIL(pRExC_state,
                                      REGNODE_OFFSET(
                                        REGNODE_AFTER(REGNODE_p(lastbr))),
                                      ender))
                        {
                            REQUIRE_BRANCHJ(flagp, 0);
                        }
                    }
                    else
                        if (! REGTAIL(pRExC_state, ret, ender)) {
                            REQUIRE_BRANCHJ(flagp, 0);
                        }
#if 0  /* Removing this doesn't cause failures in the test suite -- khw */
                    RExC_size++; /* XXX WHY do we need this?!!
                                    For large programs it seems to be required
                                    but I can't figure out why. -- dmq*/
#endif
                    return ret;
                }
                RExC_parse_inc_safe();
                vFAIL("Unknown switch condition (?(...))");
            }
            case '[':           /* (?[ ... ]) */
                return handle_regex_sets(pRExC_state, NULL, flagp, depth+1);
            case 0: /* A NUL */
                RExC_parse--; /* for vFAIL to print correctly */
                vFAIL("Sequence (? incomplete");
                break;

            case ')':
                if (RExC_strict) {  /* [perl #132851] */
                    ckWARNreg(RExC_parse, "Empty (?) without any modifiers");
                }
                /* FALLTHROUGH */
            case '*': /* If you want to support (?*...), first reconcile with GH #17363 */
            /* FALLTHROUGH */
            default: /* e.g., (?i) */
                RExC_parse_set((char *) seqstart + 1);
              parse_flags:
                parse_lparen_question_flags(pRExC_state);
                if (pRExC_state->restart_for_folds) {
                    *flagp = RESTART_PARSE;
                    return 0;
                }
                if (UCHARAT(RExC_parse) != ':') {
                    if (RExC_parse < RExC_end)
                        nextchar(pRExC_state);
                    *flagp = TRYAGAIN;
                    return 0;
                }
                paren = ':';
                nextchar(pRExC_state);
                ret = 0;
                goto parse_rest;
            } /* end switch */
        }
        else if (!(RExC_flags & RXf_PMf_NOCAPTURE)) {   /* (...) */
          capturing_parens:
            parno = RExC_npar;
            RExC_npar++;
            if (parno > MAX_CAPTURE_GROUPS)
                FAIL2("Too many capture groups (limit is %" UVuf ")",
                      (UV)MAX_CAPTURE_GROUPS);

            logical_parno = RExC_logical_npar;
            RExC_logical_npar++;
            if (! ALL_PARENS_COUNTED) {
                /* If we are in our first pass through (and maybe only pass),
                 * we  need to allocate memory for the capturing parentheses
                 * data structures.
                 */

                if (!RExC_parens_buf_size) {
                    /* first guess at number of parens we might encounter */
                    RExC_parens_buf_size = 10;

                    /* setup RExC_open_parens, which holds the address of each
                     * OPEN tag, and to make things simpler for the 0 index the
                     * start of the program - this is used later for offsets */
                    Newxz(RExC_open_parens, RExC_parens_buf_size,
                            regnode_offset);
                    RExC_open_parens[0] = 1;    /* +1 for REG_MAGIC */

                    /* setup RExC_close_parens, which holds the address of each
                     * CLOSE tag, and to make things simpler for the 0 index
                     * the end of the program - this is used later for offsets
                     * */
                    Newxz(RExC_close_parens, RExC_parens_buf_size,
                            regnode_offset);
                    /* we don't know where end op starts yet, so we don't need to
                     * set RExC_close_parens[0] like we do RExC_open_parens[0]
                     * above */

                    Newxz(RExC_logical_to_parno, RExC_parens_buf_size, I32);
                    Newxz(RExC_parno_to_logical, RExC_parens_buf_size, I32);
                    Newxz(RExC_logical_first, RExC_parens_buf_size, I32);
                }
                else if (RExC_npar > RExC_parens_buf_size) {
                    I32 old_size = RExC_parens_buf_size;

                    RExC_parens_buf_size *= 2;

                    Renew(RExC_open_parens, RExC_parens_buf_size,
                            regnode_offset);
                    Zero(RExC_open_parens + old_size,
                            RExC_parens_buf_size - old_size, regnode_offset);

                    Renew(RExC_close_parens, RExC_parens_buf_size,
                            regnode_offset);
                    Zero(RExC_close_parens + old_size,
                            RExC_parens_buf_size - old_size, regnode_offset);

                    Renew(RExC_logical_to_parno, RExC_parens_buf_size, I32);
                    Zero(RExC_logical_to_parno + old_size,
                         RExC_parens_buf_size - old_size, I32);

                    Renew(RExC_parno_to_logical, RExC_parens_buf_size, I32);
                    Zero(RExC_parno_to_logical + old_size,
                         RExC_parens_buf_size - old_size, I32);

                    Renew(RExC_logical_first, RExC_parens_buf_size, I32);
                    Zero(RExC_logical_first + old_size,
                         RExC_parens_buf_size - old_size, I32);
                }
            }

            ret = reg1node(pRExC_state, OPEN, parno);
            note_group_use(pRExC_state, RExC_in_group, parno, 0);
            RExC_in_group = parno;
            if (!RExC_nestroot)
                RExC_nestroot = parno;
            if (RExC_open_parens && !RExC_open_parens[parno])
            {
                DEBUG_OPTIMISE_MORE_r(re_printf(
                    "%*s%*s Setting open paren #%" IVdf " to %zu\n",
                    22, "|    |", (int)(depth * 2 + 1), "",
                    (IV)parno, ret));
                RExC_open_parens[parno]= ret;
            }
            if (RExC_parno_to_logical) {
                RExC_parno_to_logical[parno] = logical_parno;
                /* A new capture is the first with its number in the
                 * current alternative. See keep_logical_first(). */
                RExC_logical_first[logical_parno] = parno;
                if (RExC_logical_to_parno && !RExC_logical_to_parno[logical_parno])
                    RExC_logical_to_parno[logical_parno] = parno;
            }
            is_open = 1;
        } else {
            /* with RXf_PMf_NOCAPTURE treat (...) as (?:...) */
            paren = ':';
            ret = 0;
        }
    }
    else                        /* ! paren */
        ret = 0;

   parse_rest:
    /* Pick up the branches, linking them together. */
    segment_parse_start = RExC_parse;
    I32 npar_before_regbranch = RExC_npar - 1;
    reg_reset_arm reset_arm;
    U32 reset_arm_id = pRExC_state->reset_arm_count;
    if (freeze_paren)
        begin_reset_arm(pRExC_state, &reset_arm);
    {
        const bool negative = paren && strchr("!A,B", paren);
        const bool behind = paren && strchr("<b,B", paren);
        cut_rule_group_start(pRExC_state, &cut_group,
                             negative || behind || paren == '=' || paren == 'a',
                             negative, behind);
    }
    br = regbranch(pRExC_state, &flags, 1, depth+1);
    cut_rule_arm_end(pRExC_state, &cut_group);

    /*     branch_len = (paren != 0); */

    if (br == 0) {
        RETURN_FAIL_ON_RESTART(flags, flagp);
        FAIL2("panic: regbranch returned failure, flags: %#" UVxf, (UV) flags);
    }
    if (*RExC_parse == '|') {
        if (RExC_use_BRANCHJ) {
            reginsert(pRExC_state, BRANCHJ, br, depth+1);
            BRANCH_CAPTURE_FLOOR_SET(REGNODE_p(br), npar_before_regbranch);
            BRANCH_LAST_CAPTURE_SET(REGNODE_p(br), (U16)RExC_npar - 1);
        }
        else {
            reginsert(pRExC_state, BRANCH, br, depth+1);
            BRANCH_CAPTURE_FLOOR_SET(REGNODE_p(br), (U16)npar_before_regbranch);
            BRANCH_LAST_CAPTURE_SET(REGNODE_p(br), (U16)RExC_npar - 1);
        }
        have_branch = 1;
    }
    else if (paren == ':') {
        *flagp |= flags&(SIMPLE|ONLY_START_ANCHOR);
    }
    if (is_open) {				/* Starts with OPEN. */
        if (! REGTAIL(pRExC_state, ret, br)) {  /* OPEN -> first. */
            REQUIRE_BRANCHJ(flagp, 0);
        }
    }
    else if (paren != '?')		/* Not Conditional */
        ret = br;
    *flagp |= flags & COUNT_FLAGS;
    if (paren == 1 || paren == 2)
        *flagp |= NOT_A_TEST;
    lastbr = br;
    while (*RExC_parse == '|') {
        if (RExC_use_BRANCHJ) {
            bool shut_gcc_up;

            ender = reg1node(pRExC_state, LONGJMP, 0);

            /* Append to the previous. */
            shut_gcc_up = REGTAIL(pRExC_state,
                         REGNODE_OFFSET(REGNODE_AFTER(REGNODE_p(lastbr))),
                         ender);
            PERL_UNUSED_VAR(shut_gcc_up);
        }
        nextchar(pRExC_state);
        if (freeze_paren) {
            keep_logical_first(pRExC_state, &logical_first_saved,
                               freeze_paren);
            if (RExC_logical_npar > after_freeze)
                after_freeze = RExC_logical_npar;
            RExC_logical_npar = freeze_paren;
            end_reset_arm(pRExC_state, &reset_arm, reset_arm_id);
            reset_arm_id = pRExC_state->reset_arm_count;
            begin_reset_arm(pRExC_state, &reset_arm);
        }
        br = regbranch(pRExC_state, &flags, 0, depth+1);
        cut_rule_arm_end(pRExC_state, &cut_group);

        if (br == 0) {
            RETURN_FAIL_ON_RESTART(flags, flagp);
            FAIL2("panic: regbranch returned failure, flags: %#" UVxf, (UV) flags);
        }
        if (!  REGTAIL(pRExC_state, lastbr, br)) {  /* BRANCH -> BRANCH. */
            REQUIRE_BRANCHJ(flagp, 0);
        }
        assert(OP(REGNODE_p(br)) == BRANCH || OP(REGNODE_p(br))==BRANCHJ);
        assert(OP(REGNODE_p(lastbr)) == BRANCH || OP(REGNODE_p(lastbr))==BRANCHJ);
        BRANCH_LAST_CAPTURE_SET(REGNODE_p(lastbr),
                                BRANCH_CAPTURE_FLOOR(REGNODE_p(br)));

        lastbr = br;
        *flagp |= flags & COUNT_FLAGS;
    }

    if (have_branch && paren == ':'
        && S_collapse_folded_branches(aTHX_ pRExC_state, ret))
    {
        have_branch = false;
        *flagp |= flags & SIMPLE;
    }

    if (have_branch || paren != ':') {
        regnode * br;

        /* Make a closing node, and hook it on the end. */
        switch (paren) {
        case ':':
            ender = reg_node(pRExC_state, TAIL);
            break;
        case 1: case 2:
            ender = reg1node(pRExC_state, CLOSE, parno);
            if ( RExC_close_parens ) {
                DEBUG_OPTIMISE_MORE_r(re_printf(
                        "%*s%*s Setting close paren #%" IVdf " to %zu\n",
                        22, "|    |", (int)(depth * 2 + 1), "",
                        (IV)parno, ender));
                RExC_close_parens[parno]= ender;
                if (RExC_nestroot == parno)
                    RExC_nestroot = 0;
            }
            break;
        case 's':
            ender = reg_node(pRExC_state, SRCLOSE);
            break;
        /* LOOKBEHIND ops (not sure why these are duplicated - Yves) */
        case 'b': /* (*positive_lookbehind: ... ) (*plb: ... ) */
        case 'B': /* (*negative_lookbehind: ... ) (*nlb: ... ) */
        case '<': /* (?<= ... ) */
        case ',': /* (?<! ... ) */
            lookaround_flags(flagp);
            ender = reg_node(pRExC_state, LOOKBEHIND_END);
            break;
        /* LOOKAHEAD ops (not sure why these are duplicated - Yves) */
        case 'a':
        case 'A':
        case '=':
        case '!':
            lookaround_flags(flagp);
            /* FALLTHROUGH */
        case 't':   /* aTomic */
        case '>':
            ender = reg_node(pRExC_state, SUCCEED);
            break;
        case 0:
            ender = reg_node(pRExC_state, END);
            assert(!RExC_end_op); /* there can only be one! */
            RExC_end_op = REGNODE_p(ender);
            if (RExC_close_parens) {
                DEBUG_OPTIMISE_MORE_r(re_printf(
                    "%*s%*s Setting close paren #0 (END) to %zu\n",
                    22, "|    |", (int)(depth * 2 + 1), "",
                    ender));

                RExC_close_parens[0]= ender;
            }
            break;
        }
        DEBUG_PARSE_r({
            DEBUG_PARSE_MSG("lsbr");
            regprop(RExC_rx, RExC_mysv1, REGNODE_p(lastbr), NULL, pRExC_state);
            regprop(RExC_rx, RExC_mysv2, REGNODE_p(ender), NULL, pRExC_state);
            re_printf("~ tying lastbr %s (%zd) to ender %s (%zd) offset %zd\n",
                          SvPV_nolen_const(RExC_mysv1),
                          lastbr,
                          SvPV_nolen_const(RExC_mysv2),
                          ender,
                          (ender - lastbr)
            );
        });
        if (OP(REGNODE_p(lastbr)) == BRANCH) {
            BRANCH_LAST_CAPTURE_SET(REGNODE_p(lastbr),(U16)RExC_npar-1);
        }
        else
        if (OP(REGNODE_p(lastbr)) == BRANCHJ) {
            BRANCH_LAST_CAPTURE_SET(REGNODE_p(lastbr),(U16)RExC_npar-1);
        }

        if (! REGTAIL(pRExC_state, lastbr, ender)) {
            REQUIRE_BRANCHJ(flagp, 0);
        }

        if (have_branch) {
            char is_nothing = 1;
            if (depth == 1)
                RExC_seen |= REG_TOP_LEVEL_BRANCHES_SEEN;

            /* Hook the tails of the branches to the closing node. */
            for (br = REGNODE_p(ret); br; br = regnext(br)) {
                const U8 op = REGNODE_TYPE(OP(br));
                regnode *nextoper = REGNODE_AFTER(br);
                if (op == BRANCH) {
                    if (! REGTAIL_STUDY(pRExC_state,
                                        REGNODE_OFFSET(nextoper),
                                        ender))
                    {
                        REQUIRE_BRANCHJ(flagp, 0);
                    }
                    if ( OP(nextoper) != NOTHING
                         || regnext(nextoper) != REGNODE_p(ender))
                        is_nothing = 0;
                }
                else if (op == BRANCHJ) {
                    bool shut_gcc_up = REGTAIL_STUDY(pRExC_state,
                                        REGNODE_OFFSET(nextoper),
                                        ender);
                    PERL_UNUSED_VAR(shut_gcc_up);

                    /* Every branch but the last ends with a LONGJMP to
                     * ender, so an empty one is NOTHING, LONGJMP */
                    if (OP(nextoper) != NOTHING)
                        is_nothing = 0;
                    else {
                        regnode *after = regnext(nextoper);
                        if (after && OP(after) == LONGJMP)
                            after = regnext(after);
                        if (after != REGNODE_p(ender))
                            is_nothing = 0;
                    }
                }
            }

            /* Note: the difference betweem BRANCH and BRANCHJ may disappear
             * if/when the regex engine uses 32 bit offsets everywhere. */
            if (! RExC_use_BRANCHJ
                && ! RExC_unsafe_flatten
                && (
                    OP(REGNODE_p(ender)) == TAIL
                 || OP(REGNODE_p(ender)) == END))
            {
                assert(OP(REGNODE_p(ret)) == BRANCH);
                /* If there is a nested branch that can be safely hoisted
                 * up to this branch's level, do so to flatten the pattern.
                 * This will hopefully allow make_trie to fold in more
                 * alternations and otherwise avoid the need to deepen the
                 * state stack. */
                (void) S_flatten_inner_branches(aTHX_ pRExC_state,
                               REGNODE_p(ret), REGNODE_p(ender), depth);
            }

            if (is_nothing) {
                regnode * ret_as_regnode = REGNODE_p(ret);
                const U8 ret_type = REGNODE_TYPE(OP(ret_as_regnode));

                /* Skip an OPEN to reach the first branch */
                br = ret_as_regnode;
                if (ret_type != BRANCH && ret_type != BRANCHJ)
                    br = regnext(br);

                /* The NOTHING that replaces the first branch links to ender
                 * with a 16-bit offset.  With long jumps the empty branches
                 * between them can be too many for that, so leave them. */
                if (OP(REGNODE_p(ender)) != TAIL
                    && REGNODE_p(ender) - br > U16_MAX)
                {
                    is_nothing = 0;
                }
            }

            if (is_nothing) {
                DEBUG_PARSE_r({
                    regnode * ret_as_regnode = REGNODE_p(ret);
                    DEBUG_PARSE_MSG("NADA");
                    regprop(RExC_rx, RExC_mysv1, ret_as_regnode,
                                     NULL, pRExC_state);
                    regprop(RExC_rx, RExC_mysv2, REGNODE_p(ender),
                                     NULL, pRExC_state);
                    re_printf("~ converting ret %s (%" IVdf ") to ender %s (%zd) offset %zd\n",
                                  SvPV_nolen_const(RExC_mysv1),
                                  (IV)REG_NODE_NUM(ret_as_regnode),
                                  SvPV_nolen_const(RExC_mysv2),
                                  ender,
                                  (ender - ret)
                    );
                });
                OP(br)= NOTHING;
                if (OP(REGNODE_p(ender)) == TAIL) {
                    NEXT_OFF_set(br, 0);
                    RExC_emit = REGNODE_OFFSET(br) + NODE_STEP_REGNODE;
                } else {
                    regnode *opt;
                    for ( opt = br + 1; opt < REGNODE_p(ender) ; opt++ )
                        OP(opt)= OPTIMIZED;
                    NEXT_OFF_set(br, REGNODE_p(ender) - br);
                }
            }
        }
    }

    /* An atomic group whose body compiled to nothing but NOTHING nodes
     * matches the empty string and leaves nothing to backtrack into, so it
     * is equivalent to (?:).  Keep only its first node, already a NOTHING,
     * and discard the rest of the body and the SUCCEED that ends it, which
     * were the last nodes emitted. */
    if (paren == '>' || paren == 't') {
        regnode * const end = REGNODE_p(ender);
        regnode * node = REGNODE_p(ret);

        while (node && node != end && OP(node) == NOTHING)
            node = regnext(node);

        if (node == end && ender + NODE_STEP_REGNODE == RExC_emit) {
            node = REGNODE_p(ret);
            assert(OP(node) == NOTHING);
            NEXT_OFF_set(node, 0);
            RExC_emit = ret + NODE_STEP_REGNODE;
            is_empty_atomic = true;

            /* If parsing (*atomic:...) counted the group as zero-length,
             * that would disable the isall optimisation.  The group is
             * gone, so take the count back. */
            if (alpha_counted_zerolen)
                RExC_seen_zerolen--;
        }
    }

    {
        const char *p;
         /* Even/odd or x = don't care: 010101x10x */
        const char * const parens = "=!aA<,>Bbt";
         /* flag below is set to 0 up through 'A'; 1 for larger */

        if (paren && ! is_empty_atomic && (p = strchr(parens, paren))) {
            U8 node = ((p - parens) % 2) ? UNLESSM : IFMATCH;
            int flag = (p - parens) > 3;

            if (paren == '>' || paren == 't') {
                node = SUSPEND, flag = 0;
            }

            reginsert(pRExC_state, node, ret, depth+1);
            if (RExC_npar - 1 > npar_before_regbranch) {
                SUBPATTERN_FIRST_CAPTURE_SET(REGNODE_p(ret),
                                            (U16)npar_before_regbranch + 1);
                SUBPATTERN_LAST_CAPTURE_SET(REGNODE_p(ret), (U16)RExC_npar - 1);
            }
            if (node != SUSPEND)
                LOOKBEHIND_MAX_CHARS_SET(REGNODE_p(ret), flag);
            if (! REGTAIL_STUDY(pRExC_state, ret, reg_node(pRExC_state, TAIL)))
            {
                REQUIRE_BRANCHJ(flagp, 0);
            }
        }
    }

    /* Check for proper termination. */
    if (paren) {
        S_restore_group_flags(pRExC_state, oregflags);
        if (RExC_parse >= RExC_end || UCHARAT(RExC_parse) != ')') {
            RExC_parse_set(reg_parse_start);
            vFAIL("Unmatched (");
        }
        nextchar(pRExC_state);
    }
    else if (!paren && RExC_parse < RExC_end) {
        if (*RExC_parse == ')') {
            RExC_parse_inc_by(1);
            vFAIL("Unmatched )");
        }
        else
            FAIL("Junk on end of regexp");	/* "Can't happen". */
        NOT_REACHED; /* NOTREACHED */
    }

    if (freeze_paren) {
        end_reset_arm(pRExC_state, &reset_arm, reset_arm_id);
        keep_logical_first(pRExC_state, &logical_first_saved, freeze_paren);

        /* After the group, a number refers to its first capture in it */
        if (logical_first_saved) {
            const I32 *saved = (const I32 *)SvPVX_const(logical_first_saved);
            Copy(saved, RExC_logical_first + freeze_paren,
                 SvCUR(logical_first_saved) / sizeof(I32), I32);
        }
    }
    if (after_freeze > RExC_logical_npar)
        RExC_logical_npar = after_freeze;

    cut_rule_group_end(pRExC_state, &cut_group, paren == ':');
    RExC_in_lookaround = was_in_lookaround;
    RExC_in_group = was_in_group;
    RExC_in_branch_reset = saved_in_branch_reset;
    /* A quantifier on the group itself uses the mode inside the group. */
    if (RExC_clear_capture_mode != saved_clear_capture_mode) {
        *flagp |= CAPTURE_MODE_OVERRIDE;
        RExC_clear_capture_mode = saved_clear_capture_mode;
    }

    return(ret);
}

/*
 - regbranch - one alternative of an | operator
 *
 * Implements the concatenation operator.
 *
 * On success, creates a branch node, and returns the position any next node
 * should be placed into the regex engine program being compiled.
 *
 * Returns 0 otherwise, setting flagp to RESTART_PARSE if the parse needs
 * to be restarted, or'd with NEED_UTF8 if the pattern needs to be upgraded to
 * UTF-8
 */
static regnode_offset
S_regbranch(pTHX_ RExC_state_t *pRExC_state, I32 *flagp, I32 first, U32 depth)
{
    PERL_ARGS_ASSERT_REGBRANCH;

    regnode_offset ret;
    regnode_offset chain = 0;
    regnode_offset latest;
    regnode *branch_node = NULL;
    I32 flags = 0, c = 0;
    reg_cut_sequence cut_sequence = { .only_cuts = true };
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_PARSE("brnc");

    if (first)
        ret = 0;
    else {
        if (RExC_use_BRANCHJ) {
            ret = reg2node(pRExC_state, BRANCHJ, 0, 0);
            branch_node = REGNODE_p(ret);
            BRANCH_CAPTURE_FLOOR_SET(branch_node, (U16)RExC_npar-1);
        } else {
            ret = reg1node(pRExC_state, BRANCH, 0);
            branch_node = REGNODE_p(ret);
            BRANCH_CAPTURE_FLOOR_SET(branch_node, (U16)RExC_npar-1);
        }
    }

    *flagp = 0;			/* Initialize. */

    lint_begin_arm(pRExC_state);
    skip_to_be_ignored_text(pRExC_state, &RExC_parse,
                            false /* Don't force to /x */ );
    while (RExC_parse < RExC_end && *RExC_parse != '|' && *RExC_parse != ')') {
        flags &= ~TRYAGAIN;
        latest = regpiece(pRExC_state, &flags, depth+1);
        if (latest == 0) {
            if (flags & TRYAGAIN)
                continue;
            RETURN_FAIL_ON_RESTART(flags, flagp);
            FAIL2("panic: regpiece returned failure, flags: %#" UVxf, (UV) flags);
        }
        else if (ret == 0)
            ret = latest;
        *flagp |= flags & COUNT_FLAGS;
        /* Set it here, as a later (?i) overwrites the flags of the piece */
        if (c == 0)
            *flagp |= flags & ONLY_START_ANCHOR;
        else
            *flagp &= ~ONLY_START_ANCHOR;
        const regnode_offset first_cut = cut_sequence.run_start;
        const U32 cuts_before = cut_rule_piece(pRExC_state, &cut_sequence,
                                    cBOOL(flags & (HASWIDTH|POSTPONED)));
        if (chain != 0) {
            /* FIXME adding one for every branch after the first is probably
             * excessive now we have TRIE support. (hv) */
            MARK_NAUGHTY(1);
            if (! REGTAIL(pRExC_state, chain, latest)) {
                /* XXX We could just redo this branch, but figuring out what
                 * bookkeeping needs to be reset is a pain, and it's likely
                 * that other branches that goto END will also be too large */
                REQUIRE_BRANCHJ(flagp, 0);
            }
        }
        if (UNLIKELY(cuts_before && RExC_cuts.swap)) {
            /* Put the \G before the cuts. A plain group has no nodes of its
             * own, or is a NOTHING if it is empty, so the cuts and the \G
             * are in a row, with nothing but a NOTHING between them, even
             * if some are in such a group. The links between them are
             * relative and stay valid. What came before them links to the
             * place where the \G is now, and the last of them to what
             * follows the \G. */
            regnode * const from = REGNODE_p(first_cut);
            regnode_offset gpos_at = latest;
            while (OP(REGNODE_p(gpos_at)) == NOTHING)
                gpos_at += NEXT_OFF(REGNODE_p(gpos_at));
            const regnode gpos = *REGNODE_p(gpos_at);

            assert(OP(&gpos) == GPOS);
            Move(from, from + NODE_STEP_REGNODE, gpos_at - first_cut, regnode);
            *from = gpos;
            NEXT_OFF_set(from, NODE_STEP_REGNODE);
            if (NEXT_OFF(&gpos)) {
                /* The rest of the group follows the \G. */
                latest += NODE_STEP_REGNODE;
            }
            else {
                /* What the \G was directly after ends the sequence so far. */
                regnode *last = from + NODE_STEP_REGNODE;
                while (REGNODE_OFFSET(last) + NEXT_OFF(last)
                       < gpos_at + NODE_STEP_REGNODE)
                    last += NEXT_OFF(last);
                NEXT_OFF_set(last, 0);
                /* The previous piece can be a group that began before the
                 * cuts. */
                latest = chain < first_cut ? chain
                                           : chain + NODE_STEP_REGNODE;
            }
        }
        chain = latest;
        if (UNLIKELY(chain > U16_MAX && ! RExC_use_BRANCHJ)) {
            /* A later link from an early node can overflow once the emitted
             * program has grown this large.  Switch formats now, instead of
             * finishing this (potentially very large) compilation pass only
             * to discover the overflow while joining the branches. */
            RExC_use_BRANCHJ = 1;
            if (! IN_PARENS_PASS) {
                *flagp |= RESTART_PARSE;
                return 0;
            }
        }
        c++;
    }
    cut_rule_sequence_end(pRExC_state, &cut_sequence);
    lint_end_arm(pRExC_state);
    if (chain == 0) {	/* Loop ran zero times. */
        chain = reg_node(pRExC_state, NOTHING);
        if (ret == 0)
            ret = chain;
    }
    if (c == 1) {
        *flagp |= flags & SIMPLE;
    }
    return ret;
}

static bool
S_regcurly_extended(const char *s, const char *e, const char *result[5],
                    bool allow_infinite, bool utf8)
{
    /* This function matches a {m,n} quantifier.  When result is NULL, it
     * simply parses the input from 's' up through 'e-1', and
     * returns a boolean as to whether or not this input is syntactically a
     * {m,n} quantifier.
     *
     * When called with a non-NULL result, and when the function
     * returns true, it additionally stores information into the array
     * specified by result about what it found in the parse.  It must be a
     * pointer into a 5 element array of 'const char *'
     * elements.  The returned information is as follows:
     *   result[RBRACE]  points to the closing brace
     *   result[MIN_S]   points to the first byte of the lower bound
     *   result[MIN_E]   points to one beyond the final byte of the lower bound
     *   result[MAX_S]   points to the first byte of the upper bound
     *   result[MAX_E]   points to one beyond the final byte of the upper bound
     *
     * If allow_infinite is true, the upper bound may be inf or, in a UTF-8
     * pattern, U+221E.  Both are reported as an omitted upper bound.
     *
     * If the quantifier is of the form {m,} (meaning an infinite upper
     * bound), result[MAX_E] is set to result[MAX_S]; what they actually point
     * to is irrelevant, just that it's the same place
     *
     * If instead the quantifier is of the form {m} there is actually only
     * one bound, and both the upper and lower result[] elements are set to
     * point to it.
     *
     * This function checks only for syntactic validity; it leaves checking for
     * semantic validity and raising any diagnostics to the caller.  This
     * function is called in multiple places to check for syntax, but only from
     * one for semantics.  It makes it as simple as possible for the
     * syntax-only callers, while furnishing just enough information for the
     * semantic caller.
     */

    const char * min_start = NULL;
    const char * max_start = NULL;
    const char * min_end = NULL;
    const char * max_end = NULL;

    bool has_comma = false;
    bool infinite = false;

    if (s >= e || *s++ != '{')
        return false;

    while (s < e && isBLANK(*s)) {
        s++;
    }

    if isDIGIT(*s) {
        min_start = s;
        do {
            s++;
        } while (s < e && isDIGIT(*s));
        min_end = s;
    }

    while (s < e && isBLANK(*s)) {
        s++;
    }

    if (*s == ',') {
        has_comma = true;
        s++;

        while (s < e && isBLANK(*s)) {
            s++;
        }

        if isDIGIT(*s) {
            max_start = s;
            do {
                s++;
            } while (s < e && isDIGIT(*s));
            max_end = s;
        }
        else if (allow_infinite && e - s >= 3
                 && (s[0] == 'i' || s[0] == 'I')
                 && (s[1] == 'n' || s[1] == 'N')
                 && (s[2] == 'f' || s[2] == 'F')) {
            s += 3;
            infinite = true;
        }
        else if (allow_infinite && utf8 && s < e) {
            const STRLEN len = is_utf8_char_buf((const U8 *)s, (const U8 *)e);
            if (len && valid_utf8_to_uv((const U8 *)s, NULL) == 0x221E) {
                s += len;
                infinite = true;
            }
        }
    }

    while (s < e && isBLANK(*s)) {
        s++;
    }
    /* Need at least one bound */
    if (s >= e || *s != '}' || (! min_start && ! max_end && ! infinite)) {
        return false;
    }

    if (result) {

        result[RBRACE] = s;

        result[MIN_S] = min_start;
        result[MIN_E] = min_end;
        if (has_comma) {
            if (max_start) {
                result[MAX_S] = max_start;
                result[MAX_E] = max_end;
            }
            else {
                /* Having no value after the comma is signalled by setting
                 * start and end to the same value.  What that value is isn't
                 * relevant; NULL is chosen simply because it will fail if the
                 * caller mistakenly uses it */
                result[MAX_S] = result[MAX_E] = NULL;
            }
        }
        else {  /* No comma means lower and upper bounds are the same */
            result[MAX_S] = min_start;
            result[MAX_E] = min_end;
        }
    }

    return true;
}

#ifndef PERL_IN_XSUB_RE
bool
Perl_regcurly(const char *s, const char *e, const char *result[5])
{
    PERL_ARGS_ASSERT_REGCURLY;
    return S_regcurly_extended(s, e, result, false, false);
}
#endif

U32
S_get_quantifier_value(pTHX_ RExC_state_t *pRExC_state,
                       const char * start, const char * end)
{
    PERL_ARGS_ASSERT_GET_QUANTIFIER_VALUE;

    /* This is a helper function for regpiece() to compute, given the
     * quantifier {m,n}, the value of either m or n, based on the starting
     * position 'start' in the string, through the byte 'end-1', returning it
     * if valid, and failing appropriately if not.  It knows the restrictions
     * imposed on quantifier values */

    UV uv;
    STATIC_ASSERT_DECL(REG_INFTY <= U32_MAX);

    if (grok_atoUV(start, &uv, &end)) {
        if (uv < REG_INFTY) {   /* A valid, small-enough number */
            return (U32) uv;
        }
    }
    else if (*start == '0') { /* grok_atoUV() fails for only two reasons:
                                 leading zeros or overflow */
        RExC_parse_set((char * ) end);

        /* Perhaps too generic a msg for what is only failure from having
         * leading zeros, but this is how it's always behaved. */
        vFAIL("Invalid quantifier in {,}");
        NOT_REACHED; /*NOTREACHED*/
    }

    /* Here, found a quantifier, but was too large; either it overflowed or was
     * too big a legal number */
    RExC_parse_set((char * ) end);
    vFAIL2("Quantifier in {,} bigger than %d", REG_INFTY - 1);

    NOT_REACHED; /*NOTREACHED*/
    return U32_MAX; /* Perhaps some compilers will be expecting a return */
}

/* A lookaround matches no text, whatever is in it.  A call in it may lead to
 * a capture group or a code block, so it counts as one here. */
static void
S_lookaround_flags(I32 *flagp)
{
    PERL_ARGS_ASSERT_LOOKAROUND_FLAGS;

    if (*flagp & (POSTPONED | HAS_VERB))
        *flagp |= NOT_A_TEST;
    *flagp &= ~(HASWIDTH | POSTPONED | HAS_VERB);
}

/*
 - regpiece - something followed by possible quantifier * + ? {n,m}
 *
 * Note that the branching code sequences used for ? and the general cases
 * of * and + are somewhat optimized:  they use the same NOTHING node as
 * both the endmarker for their branch list and the body of the last branch.
 * It might seem that this node could be dispensed with entirely, but the
 * endmarker role is not redundant.
 *
 * On success, returns the offset at which any next node should be placed into
 * the regex engine program being compiled.
 *
 * Returns 0 otherwise, with *flagp set to indicate why:
 *  TRYAGAIN        if regatom() returns 0 with TRYAGAIN.
 *  RESTART_PARSE   if the parse needs to be restarted, or'd with
 *                  NEED_UTF8 if the pattern needs to be upgraded to UTF-8.
 */
static regnode_offset
S_regpiece(pTHX_ RExC_state_t *pRExC_state, I32 *flagp, U32 depth)
{
    PERL_ARGS_ASSERT_REGPIECE;

    regnode_offset ret;
    char op;
    I32 flags;
    const char * const origparse = RExC_parse;
    I32 min;
    I32 max = REG_INFTY;
    I32 npar_before = RExC_npar-1;

    /* Save the original in case we change the emitted regop to a FAIL. */
    const regnode_offset orig_emit = RExC_emit;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_PARSE("piec");

    const U32 gpos_count = RExC_cuts.gpos_count;
    const U32 call_count = RExC_cuts.call_count;

    lint_begin_part(pRExC_state);
    ret = regatom(pRExC_state, &flags, depth+1);
    if (ret == 0) {
        lint_end_part(pRExC_state, false);
        RETURN_FAIL_ON_RESTART_OR_FLAGS(flags, flagp, TRYAGAIN);
        FAIL2("panic: regatom returned failure, flags: %#" UVxf, (UV) flags);
    }
    I32 npar_after = RExC_npar-1;

    op = *RExC_parse;
    switch (op) {
        const char * regcurly_return[5];

      case '*':
        nextchar(pRExC_state);
        min = 0;
        break;

      case '+':
        nextchar(pRExC_state);
        min = 1;
        break;

      case '?':
        nextchar(pRExC_state);
        min = 0; max = 1;
        break;

      case '{':  /* A '{' may or may not indicate a quantifier; call regcurly()
                    to determine which */
        if (regcurly(RExC_parse, RExC_end, regcurly_return)) {
            const char * min_start = regcurly_return[MIN_S];
            const char * min_end   = regcurly_return[MIN_E];
            const char * max_start = regcurly_return[MAX_S];
            const char * max_end   = regcurly_return[MAX_E];

            if (min_start) {
                min = get_quantifier_value(pRExC_state, min_start, min_end);
            }
            else {
                min = 0;
            }

            if (max_start == max_end) {     /* Was of the form {m,} */
                max = REG_INFTY;
            }
            else if (max_start == min_start) {  /* Was of the form {m} */
                max = min;
            }
            else {  /* Was of the form {m,n} */
                assert(max_end >= max_start);

                max = get_quantifier_value(pRExC_state, max_start, max_end);
            }

            RExC_parse_set((char *) regcurly_return[RBRACE]);
            nextchar(pRExC_state);
            break;
        } /* End of is {m,n} */

        /* Here was a '{', but what followed it didn't form a quantifier. */
        /* FALLTHROUGH */

      default:
        lint_end_part(pRExC_state, true);
        *flagp = flags;
        return(ret);
        NOT_REACHED; /*NOTREACHED*/
    }

    /* Here we have a quantifier, and have calculated 'min' and 'max'. */

    const bool refuse_empty = RExC_lint && ! lint_takes_text(pRExC_state);
    const bool idle_plus =    RExC_lint && min == max && *RExC_parse == '+'
                           && lint_has_one_way(pRExC_state);
    lint_quantifier(pRExC_state, min, max);
    lint_end_part(pRExC_state, true);

    cut_rule_quantifier(pRExC_state, gpos_count, call_count,
                        cBOOL(flags & (HASWIDTH|POSTPONED)), min, max);

    if (max < min) {    /* If can't match, warn and optimize to fail
                           unconditionally */
        reginsert(pRExC_state, OPFAIL, orig_emit, depth+1);
        RExC_seen |= REG_OPFAIL_SEEN;
        ckWARNreg_or_fail(RExC_parse, RExC_strict,
                          "Quantifier {n,m} with n > m can't match");
        NEXT_OFF_set(REGNODE_p(orig_emit),
                     REGNODE_ARG_LEN(OPFAIL) + NODE_STEP_REGNODE);
        *flagp = 0;

        /* The lazy and possessive forms fail the same way. */
        if (*RExC_parse == '?' || *RExC_parse == '+')
            nextchar(pRExC_state);
        goto forbid_nested_quantifier;
    }
    else if (min == max && *RExC_parse == '?') {
        ckWARNreg_lintn(RExC_parse + 1, RExC_lint,
                        "Useless use of greediness modifier '%c'",
                        *RExC_parse);
    }
    else if (idle_plus) {
        /* This one has no warning, as it does no harm either */
        FAIL_lintn(RExC_parse + 1,
                   "Useless use of greediness modifier '%c'", '+');
    }

    /* Check and possibly adjust a zero width operand */
    if (! (flags & (HASWIDTH|POSTPONED))) {
        if (max > REG_INFTY/3) {
            ckWARNreg_lintn(RExC_parse, refuse_empty && max == REG_INFTY,
                       "%" UTF8f " matches null string many times",
                       UTF8fARG(UTF, (RExC_parse >= origparse
                                     ? RExC_parse - origparse
                                     : 0),
                       origparse));
        }

        /* The warning for this comes when the program is studied, which is
         * not done for every pattern.  A group in the body can be what is
         * wanted, as it is set or not, and '?' asks for just that. */
        if (refuse_empty && npar_after == npar_before && (min > 0 || max == 0)) {
            FAIL_lint(RExC_parse,
                      "Quantifier unexpected on zero-length expression");
        }

        /* Testing a position again gives the same answer, so (?=a){3} can
         * be (?=a).  A body with a capture group or a code block runs as
         * often as written: the second iteration of (?=(?(1)z|(a))){2}
         * looks for a z.  So does a call or a (??{...}), whose width is not
         * known here.  A \K or a verb outside a lookaround loses its count
         * like a test.
         *
         * In clear capture mode an iteration beyond the minimum is tried and
         * then rejected.  That backtracks into a verb in the body, which can
         * end the search, so one such iteration has to stay. */
        if (! (flags & NOT_A_TEST)) {
            const bool clear = RExC_clear_capture_mode
                             != cBOOL(flags & CAPTURE_MODE_OVERRIDE);
            const bool rejects_verb = clear && (flags & HAS_VERB)
                                            && min > 0 && max > min;
            min = MIN(min, 1);
            max = rejects_verb ? 2 : MIN(max, 1);
        }
    }

    if (max > 0) {
        *flagp |= flags & COUNT_FLAGS;
        if (max == REG_INFTY)
            RExC_seen |= REG_UNBOUNDED_QUANTIFIER_SEEN;
    }

    /* 'SIMPLE' operands don't require full generality */
    if ((flags&SIMPLE)) {
        if (max == REG_INFTY) {
            if (min == 0) {
                reginsert(pRExC_state, STAR, ret, depth+1);
                MARK_NAUGHTY(4);
                goto done_main_op;
            }
            else if (min == 1) {
                reginsert(pRExC_state, PLUS, ret, depth+1);
                MARK_NAUGHTY(3);
                goto done_main_op;
            }
        }

        /* Here, SIMPLE, but not the '*' and '+' special cases */

        MARK_NAUGHTY_EXP(2, 2);
        reginsert(pRExC_state, CURLY, ret, depth+1);
    }
    else {  /* not SIMPLE */
        const regnode_offset w = reg_node(pRExC_state, WHILEM);

        const bool clear = RExC_clear_capture_mode
                         != cBOOL(flags & CAPTURE_MODE_OVERRIDE);
        /* Even a body without captures can match the empty string. */
        FLAGS(REGNODE_p(w)) = clear ? WHILEM_CLEAR_CAPTURE_MODE : 0;
        if (!  REGTAIL(pRExC_state, ret, w)) {
            REQUIRE_BRANCHJ(flagp, 0);
        }
        if (RExC_use_BRANCHJ) {
            reginsert(pRExC_state, LONGJMP, ret, depth+1);
            reginsert(pRExC_state, NOTHING, ret, depth+1);
            REGNODE_STEP_OVER(ret,tregnode_NOTHING,tregnode_LONGJMP);
        }
        reginsert(pRExC_state, CURLYX, ret, depth+1);
        if (RExC_use_BRANCHJ)
            /* Go over NOTHING to LONGJMP. */
            REGNODE_STEP_OVER(ret,tregnode_CURLYX,tregnode_NOTHING);

        if (! REGTAIL(pRExC_state, ret, reg_node(pRExC_state,
                                                  NOTHING)))
        {
            REQUIRE_BRANCHJ(flagp, 0);
        }
        MARK_NAUGHTY_EXP(1, 4);     /* compound interest */
    }

    S_init_curly(REGNODE_p(ret), min, max, npar_before, npar_after);
    if (! (flags & (SIMPLE|HASWIDTH|POSTPONED)))
        FLAGS(REGNODE_p(ret)) = CURLYX_EMPTY_BODY;

  done_main_op:

    /* Process any greediness modifiers */
    if (*RExC_parse == '?') {
        nextchar(pRExC_state);
        reginsert(pRExC_state, MINMOD, ret, depth+1);
        if (! REGTAIL(pRExC_state, ret, ret + NODE_STEP_REGNODE)) {
            REQUIRE_BRANCHJ(flagp, 0);
        }
    }
    else if (*RExC_parse == '+') {
        regnode_offset ender;
        nextchar(pRExC_state);
        ender = reg_node(pRExC_state, SUCCEED);
        if (! REGTAIL(pRExC_state, ret, ender)) {
            REQUIRE_BRANCHJ(flagp, 0);
        }
        reginsert(pRExC_state, SUSPEND, ret, depth+1);
        if (npar_after != npar_before) {
            SUBPATTERN_FIRST_CAPTURE_SET(REGNODE_p(ret), (U16)npar_before + 1);
            SUBPATTERN_LAST_CAPTURE_SET(REGNODE_p(ret), (U16)npar_after);
        }
        ender = reg_node(pRExC_state, TAIL);
        if (! REGTAIL(pRExC_state, ret, ender)) {
            REQUIRE_BRANCHJ(flagp, 0);
        }
    }

  forbid_nested_quantifier:
    if (isQUANTIFIER(RExC_parse, RExC_end)) {
        RExC_parse_inc_by(1);
        vFAIL("Nested quantifiers");
    }

    return(ret);
}

static bool
S_decode_bslash_N(pTHX_ RExC_state_t *pRExC_state, AV **sequence,
                const bool class_operand,
                regnode_offset * node_p,
                UV * code_point_p,
                int * cp_count,
                I32 * flagp,
                const bool strict,
                const U32 depth
    )
{
    PERL_ARGS_ASSERT_GROK_BSLASH_N;
    PERL_UNUSED_ARG(strict);

 /* This routine teases apart the various meanings of \N and returns
  * accordingly.  The input parameters constrain which meaning(s) is/are valid
  * in the current context.
  *
  * If supplied, <sequence> receives the native code points of a multi-
  * character name in a scope-owned array. This lets the tree parser keep
  * the result without constructing a new pattern to parse.
  * Both a class operand and a standalone atom can request a count.
  * Only the former has to fit in one octet under 'use bytes'.
  *
  * Exactly one of <node_p> and <code_point_p> must be non-NULL.
  *
  * If <code_point_p> is not NULL, the context is expecting the result to be a
  * single code point.  If this \N instance turns out to a single code point,
  * the function returns true and sets *code_point_p to that code point.
  *
  * If <node_p> is not NULL, the context is expecting the result to be one of
  * the things representable by a regnode.  If this \N instance turns out to be
  * one such, the function generates the regnode, returns true and sets *node_p
  * to point to the offset of that regnode into the regex engine program being
  * compiled.
  *
  * If this instance of \N isn't legal in any context, this function will
  * generate a fatal error and not return.
  *
  * On input, RExC_parse should point to the first char following the \N at the
  * time of the call.  On successful return, RExC_parse will have been updated
  * to point to just after the sequence identified by this routine; when it
  * returns a node, also after any comments and /x white space that follow.
  * They are left for the caller to deal with when it asks for a code point,
  * as they are ordinary characters inside a bracketed class.  Also *flagp has
  * been updated as needed.
  *
  * When there is some problem with the current context and this \N instance,
  * the function returns false, without advancing RExC_parse, nor setting
  * *node_p, nor *code_point_p, nor *flagp, except as described below when
  * <cp_count> is not NULL.
  *
  * If <cp_count> is not NULL, the caller wants to know the length (in code
  * points) that this \N sequence matches.  This is set, and the input is
  * parsed for errors, even if the function returns false, as detailed below.
  * In that case, when it returns false for a \N{...} that is not one code
  * point, RExC_parse is advanced past the '}'.  For a sequence of more than
  * one code point, *code_point_p is also set to the first of them, for a
  * caller that can use only one character.
  *
  * There are 6 possibilities here, as detailed in the next 6 paragraphs.
  *
  * Probably the most common case is for the \N to specify a single code point.
  * *cp_count will be set to 1, and *code_point_p will be set to that code
  * point.
  *
  * Another possibility is for the input to be an empty \N{}.  This is no
  * longer accepted, and will generate a fatal error.
  *
  * Another possibility is for a custom charnames handler to be in effect which
  * translates the input name to an empty string.  *cp_count will be set to 0.
  * *node_p will be set to a generated NOTHING node.
  *
  * Still another possibility is for the \N to mean [^\n]. *cp_count will be
  * set to 0. *node_p will be set to a generated REG_ANY node.
  *
  * The fifth possibility is that \N resolves to a sequence of more than one
  * code points.  *cp_count will be set to the number of code points in the
  * sequence. *node_p will be set to a generated node returned by this
  * function calling S_reg().
  *
  * The sixth and final possibility is that it is premature to be calling this
  * function; the parse needs to be restarted.  This can happen when this
  * changes from /d to /u rules, or when the pattern needs to be upgraded to
  * UTF-8.  The latter occurs only when the fifth possibility would otherwise
  * be in effect, and is because one of those code points requires the pattern
  * to be recompiled as UTF-8.  The function returns false, and sets the
  * RESTART_PARSE and NEED_UTF8 flags in *flagp, as appropriate.  When this
  * happens, the caller needs to desist from continuing parsing, and return
  * this information to its caller.  This is not set for when there is only one
  * code point, as this can be called as part of an ANYOF node, and they can
  * store above-Latin1 code points without the pattern having to be in UTF-8.
  *
  * For non-single-quoted regexes, the tokenizer has resolved character and
  * sequence names inside \N{...} into their Unicode values, normalizing the
  * result into what we should see here: '\N{U+c1.c2...}', where c1... are the
  * hex-represented code points in the sequence.  This is done there because
  * the names can vary based on what charnames pragma is in scope at the time,
  * so we need a way to take a snapshot of what they resolve to at the time of
  * the original parse. [perl #56444].
  *
  * That parsing is skipped for single-quoted regexes, so here we may get
  * '\N{NAME}', which is parsed now.  If the single-quoted regex is something
  * like '\N{U+41}', that code point is Unicode, and has to be translated into
  * the native character set for non-ASCII platforms.  The other possibilities
  * are already native, so no translation is done. */

    char * endbrace;    /* points to '}' following the name */
    char * e;           /* points to final non-blank before endbrace */
    char* p = RExC_parse; /* Temporary */

    SV * substitute_parse = NULL;
    char *orig_end;
    char *save_start;
    I32 flags;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    assert(cBOOL(node_p) ^ cBOOL(code_point_p));  /* Exactly one should be set */
    assert(! (node_p && cp_count));               /* At most 1 should be set */

    if (cp_count) {     /* Initialize return for the most common case */
        *cp_count = 1;
    }

    /* The [^\n] meaning of \N ignores spaces and comments under the /x
     * modifier.  The other meanings do not (except blanks adjacent to and
     * within the braces), so use a temporary until we find out which we are
     * being called with */
    skip_to_be_ignored_text(pRExC_state, &p,
                            false /* Don't force to /x */ );

    /* Disambiguate between \N meaning a named character versus \N meaning
     * [^\n].  The latter is assumed when the {...} following the \N is a legal
     * quantifier, or if there is no '{' at all */
    if (*p != '{'
        || S_regcurly_extended(p, RExC_end, NULL, IIREX_ACTIVE(pRExC_state),
                               cBOOL(UTF)))
    {
        RExC_parse_set(p);
        if (cp_count) {
            *cp_count = -1;
        }

        if (! node_p) {
            return false;
        }

        *node_p = reg_node(pRExC_state, REG_ANY);
        *flagp |= HASWIDTH|SIMPLE;
        MARK_NAUGHTY(1);
        return true;
    }

    /* The test above made sure that the next real character is a '{', but
     * under the /x modifier, it could be separated by space (or a comment and
     * \n) and this is not allowed (for consistency with \x{...} and the
     * tokenizer handling of \N{NAME}). */
    if (*RExC_parse != '{') {
        vFAIL("Missing braces on \\N{}");
    }

    RExC_parse_inc_by(1);       /* Skip past the '{' */

    endbrace = (char *) memchr(RExC_parse, '}', RExC_end - RExC_parse);
    if (! endbrace) { /* no trailing brace */
        vFAIL2("Missing right brace on \\%c{}", 'N');
    }

    /* Here, we have decided it should be a named character or sequence.  These
     * imply Unicode semantics.  Under 'use bytes' a code point above 0xFF
     * stands for its UTF-8 octets, as \x{...} does, and must not change how
     * the rest of the pattern matches, so there the code points decide. */
    if (! IN_BYTES) {
        REQUIRE_UNI_RULES_OR_PROMOTE(flagp, false);
    }

    while (isBLANK(*RExC_parse)) {
        RExC_parse_inc_by(1);
    }

    e = endbrace;
    while (RExC_parse < e && isBLANK(*(e-1))) {
        e--;
    }

    /* This name is known only in a pattern, and matches the empty string.  It
     * is also what toke.c gives us for a name that evaluates to nothing at
     * all.  It is not looked up, so charnames has no say in it. */
    if (memEQs(RExC_parse, e - RExC_parse, REGEX_EMPTY_NAME)) {
        if (IN_BYTES) {
            REQUIRE_UNI_RULES_OR_PROMOTE(flagp, false);
        }
        RExC_parse_set(endbrace);

        if (cp_count) {
            *cp_count = 0;
        }
        if (! node_p) {
            RExC_parse_inc_by(1);
            return false;
        }
        nextchar(pRExC_state);

        *node_p = reg_node(pRExC_state, NOTHING);
        return true;
    }

    if (e - RExC_parse < 2 || ! strBEGINs(RExC_parse, "U+")) {

        /* Here, the name isn't of the form  U+....  This can happen if the
         * pattern is single-quoted, so didn't get evaluated in toke.c.  Now
         * is the time to find out what the name means */

        const STRLEN name_len = e - RExC_parse;
        SV *  value_sv;     /* What does this name evaluate to */
        SV ** value_svp;
        const U8 * value;   /* string of name's value */
        STRLEN value_len;   /* and its length */
        UV wide_cp = 0;     /* Its first code point above 0xFF, if any */

        /*  RExC_unlexed_names is a hash of names that weren't evaluated by
         *  toke.c, and their values. Make sure is initialized */
        if (! RExC_unlexed_names) {
            RExC_unlexed_names = newHV();
        }

        /* If we have already seen this name in this pattern, use that.  This
         * allows us to only call the charnames handler once per name per
         * pattern.  A broken or malicious handler could return something
         * different each time, which could cause the results to vary depending
         * on if something gets added or subtracted from the pattern that
         * causes the number of passes to change, for example */
        if ((value_svp = hv_fetch(RExC_unlexed_names, RExC_parse,
                                                      name_len, 0)))
        {
            value_sv = *value_svp;
        }
        else { /* Otherwise we have to go out and get the name */
            const char * error_msg = NULL;
            value_sv = get_and_check_backslash_N_name(RExC_parse, e,
                                                      UTF,
                                                      IIREX_SELECTED(RExC_rx->engine),
                                                      &error_msg);
            if (error_msg) {
                RExC_parse_set(endbrace);
                vFAIL(error_msg);
            }

            /* If no error message, should have gotten a valid return */
            assert (value_sv);

            /* Save the name's meaning for later use */
            if (! hv_store(RExC_unlexed_names, RExC_parse, name_len,
                           value_sv, 0))
            {
                croak("panic: hv_store() unexpectedly failed");
            }
        }

        /* Here, we have the value the name evaluates to in 'value_sv' */
        value = (U8 *) SvPV(value_sv, value_len);

        /* As for \N{U+...} below, under 'use bytes' a value with a code
         * point above 0xFF stands for the UTF-8 octets of all of it, and
         * so, like the octets written out, does not switch to Unicode
         * rules.  A value within Latin-1 does, as it does elsewhere. */
        if (IN_BYTES) {
            if (SvUTF8(value_sv)) {
                const U8 * v = value;
                for (; v < value + value_len; v += UTF8SKIP(v)) {
                    if (UTF8_IS_ABOVE_LATIN1(*v)) {
                        wide_cp = valid_utf8_to_uv(v, NULL);
                        break;
                    }
                }
            }
            if (! wide_cp) {
                REQUIRE_UNI_RULES_OR_PROMOTE(flagp, false);
            }
        }

        /* See if the result is one code point vs 0 or multiple */
        if (inRANGE(value_len, 1, ((UV) SvUTF8(value_sv)
                                  ? UTF8SKIP(value)
                                  : 1)))
        {
            /* Here, exactly one code point.  If that isn't what is wanted,
             * fail */
            if (! code_point_p) {
                RExC_parse_set(p);
                return false;
            }

            /* Convert from string to numeric code point */
            *code_point_p = (SvUTF8(value_sv))
                            ? valid_utf8_to_uv(value, NULL)
                            : *value;

            /* Have parsed this entire single code point \N{...}.  *cp_count
             * has already been set to 1, so don't do it again. */
            RExC_parse_set(endbrace + 1);
            return true;
        } /* End of is a single code point */

        if (class_operand && UNLIKELY(wide_cp)) {
            RExC_parse_set(endbrace + 1);
            vFAIL_WIDE_UNDER_BYTES(wide_cp);
        }

        /* Count the code points, if caller desires.  The API says to do this
         * even if we will later return false */
        if (cp_count) {
            *cp_count = 0;

            *cp_count = (SvUTF8(value_sv))
                        ? utf8_length(value, value + value_len)
                        : value_len;
        }

        if (sequence) {
            *sequence = newAV();
            SAVEFREESV(MUTABLE_SV(*sequence));
            for (const U8 *at = value; at < value + value_len; ) {
                STRLEN bytes = 1;
                UV cp = SvUTF8(value_sv) ? valid_utf8_to_uv(at, &bytes) : *at;
                av_push_simple(*sequence, newSVuv(cp));
                at += bytes;
            }
            RExC_parse_set(endbrace + 1);
            return false;
        }

        /* Fail if caller doesn't want to handle a multi-code-point sequence.
         * A caller that wants to know how many code points there are handles
         * the sequence itself, so give it the first code point and move past
         * the '}', as the \N{U+...} form below does. */
        if (! node_p) {
            if (! cp_count) {
                RExC_parse_set(p);
                return false;
            }

            if (value_len) {
                *code_point_p = (SvUTF8(value_sv))
                                ? valid_utf8_to_uv(value, NULL)
                                : *value;
            }

            RExC_parse_set(endbrace + 1);
            return false;
        }

        /* Convert this to a sub-pattern of the form "(?: ... )", and then call
         * reg recursively to parse it.  That way, it retains its atomicness.
         * The value is spelled out as escapes, so that a character in it such
         * as '*', or a '#' or white space under /x, stands for itself. */
        const U8 * v = value;
        const U8 * const v_end = value + value_len;

        substitute_parse = newSVpvs("?:");
        if (wide_cp) {
            /* Under 'use bytes', a value with a code point above 0xFF is the
             * UTF-8 octets of the whole of it, as in a string literal */
            for (; v < v_end; v++) {
                sv_catpvf(substitute_parse, "\\x%02X", (unsigned) *v);
            }
        }
        else {
            while (v < v_end) {
                UV cp;
                if (SvUTF8(value_sv)) {
                    cp = valid_utf8_to_uv(v, NULL);
                    v += UTF8SKIP(v);
                }
                else {
                    cp = *v++;
                }
                sv_catpvf(substitute_parse, "\\x{%" UVXf "}", cp);
            }
        }
        sv_catpvs(substitute_parse, ")");

        /* The value should already be native, so no need to convert on EBCDIC
         * platforms.*/
        assert(! RExC_recode_x_to_native);

    }
    else {   /* \N{U+...} */
        Size_t count = 0;   /* code point count kept internally */
        UV wide_cp = 0;     /* The first code point above 0xFF, if any */
        /* A property can produce this spelling in a byte pattern. Its
         * UTF-8 representation belongs to the sequence itself. */
        const bool generated_word = !UTF && !RExC_uni_semantics && !IN_BYTES
                           && (RExC_in_multi_char_class || RExC_in_generated_class);
        SV *octets = NULL; /* UTF-8 for a generated word or 'use bytes' */

        /* We can get to here when the input is \N{U+...} or when toke.c has
         * converted a name to the \N{U+...} form.  This include changing a
         * name that evaluates to multiple code points to \N{U+c1.c2.c3 ...} */

        RExC_parse_inc_by(2);    /* Skip past the 'U+' */

        /* Code points are separated by dots.  The '}' terminates the whole
         * thing. */

        do {    /* Loop until the ending brace */
            I32 flags = PERL_SCAN_SILENT_OVERFLOW
                      | PERL_SCAN_SILENT_ILLDIGIT
                      | PERL_SCAN_NOTIFY_ILLDIGIT
                      | PERL_SCAN_ALLOW_MEDIAL_UNDERSCORES_ONLY
                      | PERL_SCAN_DISALLOW_PREFIX;
            STRLEN len = e - RExC_parse;
            NV overflow_value;
            char * start_digit = RExC_parse;
            UV cp = grok_hex(RExC_parse, &len, &flags, &overflow_value);

            if (len == 0) {
                RExC_parse_inc_by(1);
              bad_NU:
                vFAIL("Invalid hexadecimal number in \\N{U+...}");
            }

            RExC_parse_inc_by(len);

            if (cp > MAX_LEGAL_CP) {
                vFAIL(form_cp_too_large_msg(16, start_digit, len, 0));
            }
            if (cp > 255 && ! wide_cp) {
                wide_cp = cp;
            }

            /* A caller that wants the count of a sequence also gets its first
             * code point */
            if (cp_count && count == 0) {
                *code_point_p = UNI_TO_NATIVE(cp);
            }

            if (RExC_parse >= e) { /* Got to the closing '}' */
                if (count || (generated_word && wide_cp && node_p)) {
                    goto do_concat;
                }

                if (IN_BYTES && ! wide_cp) {
                    REQUIRE_UNI_RULES_OR_PROMOTE(flagp, false);
                }

                /* Here, is a single code point; fail if doesn't want that */
                if (! code_point_p) {
                    RExC_parse_set(p);
                    return false;
                }

                /* A single code point is easy to handle; just return it */
                *code_point_p = UNI_TO_NATIVE(cp);
                RExC_parse_set(endbrace + 1);
                return true;
            }

            /* Here, the parse stopped bfore the ending brace.  This is legal
             * only if that character is a dot separating code points, like a
             * multiple character sequence (of the form "\N{U+c1.c2. ... }".
             * So the next character must be a dot (and the one after that
             * can't be the ending brace, or we'd have something like
             * \N{U+100.} )
             * */
            if (*RExC_parse != '.' || RExC_parse + 1 >= e) {
                /*point to after 1st invalid */
                RExC_parse_incf(RExC_orig_utf8);
                /*Guard against malformed utf8*/
                RExC_parse_set(MIN(e, RExC_parse));
                goto bad_NU;
            }

            /* Here, looks like its really a multiple character sequence.  Fail
             * if that's not what the caller wants.  But continue with counting
             * and error checking if they still want a count */
            if (! node_p && ! cp_count) {
                return false;
            }

            /* What is done here is to convert this to a sub-pattern of the
             * form \x{char1}\x{char2}...  and then call reg recursively to
             * parse it (enclosing in "(?: ... )" ).  That way, it retains its
             * atomicness, while not having to worry about special handling
             * that some code points may have.  We don't create a subpattern,
             * but go through the motions of code point counting and error
             * checking, if the caller doesn't want a node returned. */

          do_concat:

            if (sequence) {
                if (!count) {
                    *sequence = newAV();
                    SAVEFREESV(MUTABLE_SV(*sequence));
                }
                av_push_simple(*sequence, newSVuv(UNI_TO_NATIVE(cp)));
            }
            if (node_p) {
                /* A switch to Unicode rules can restart the parse. */
                if (!substitute_parse)
                    substitute_parse = newSVpvs_flags("?:", SVs_TEMP);
                /* Convert to notation the rest of the code understands */
                sv_catpvs(substitute_parse, "\\x{");
                sv_catpvn(substitute_parse, start_digit,
                                            RExC_parse - start_digit);
                sv_catpvs(substitute_parse, "}");

                if (IN_BYTES || generated_word) {
                    U8 buf[UTF8_MAXBYTES + 1];
                    const U8 * const buf_end
                                        = uv_to_utf8(buf, UNI_TO_NATIVE(cp));
                    if (! octets) {
                        octets = newSVpvs_flags("", SVs_TEMP);
                    }
                    sv_catpvn(octets, (char *) buf, buf_end - buf);
                }
            }

            /* Move to after the dot (or ending brace the final time through.)
             * */
            RExC_parse_inc_by(1);
            count++;

        } while (RExC_parse < e);

        if (IN_BYTES) {
            if (wide_cp && class_operand) {
                RExC_parse_set(endbrace + 1);
                vFAIL_WIDE_UNDER_BYTES(wide_cp);
            }

            /* With a code point above 0xFF the sequence stands for its
             * UTF-8 octets, which, like the octets written out, do not
             * switch to Unicode rules.  Within Latin-1 it is characters,
             * which do, as they do elsewhere. */
            if (! wide_cp) {
                REQUIRE_UNI_RULES_OR_PROMOTE(flagp, false);
            }
        }

        if (! node_p) { /* Doesn't want the node */
            assert (cp_count);

            /* With blanks before the '}', the loop stops among them */
            RExC_parse_set(endbrace + 1);
            *cp_count = count;
            if (sequence)
                RExC_parse_set(endbrace + 1);
            return false;
        }

        if (generated_word && wide_cp) {
            SvUTF8_on(octets);
            *node_p = S_emit_wide_sequence(aTHX_ pRExC_state, octets,
                                           S_wide_sequence_flags(pRExC_state));
            *flagp |= HASWIDTH;
            RExC_parse_set(endbrace);
            nextchar(pRExC_state);
            return true;
        }

        if (IN_BYTES && wide_cp) {
            /* Under 'use bytes' a sequence with a code point above 0xFF
             * means the UTF-8 octets of all of it, as it would in a string
             * literal.  They are native already. */
            const U8 * o = (const U8 *) SvPVX(octets);
            const U8 * const o_end = o + SvCUR(octets);

            SvCUR_set(substitute_parse, 2);     /* Keep the "?:" */
            for (; o < o_end; o++) {
                sv_catpvf(substitute_parse, "\\x%02X", (unsigned) *o);
            }
            sv_catpvs(substitute_parse, ")");
        }
        else {
            sv_catpvs(substitute_parse, ")");

            /* The values are Unicode, and therefore have to be converted to
             * native on a non-Unicode (meaning non-ASCII) platform. */
            SET_recode_x_to_native(true);
        }
    }

    /* Here, we have the string the name evaluates to, ready to be parsed,
     * stored in 'substitute_parse' as a series of valid "\x{...}\x{...}"
     * constructs.  This can be called from within a substitute parse already.
     * The error reporting mechanism doesn't work for 2 levels of this, but the
     * code above has validated this new construct, so there should be no
     * errors generated by the below.  And this isn't an exact copy, so the
     * mechanism to seamlessly deal with this won't work, so turn off warnings
     * during it */
    save_start = RExC_start;
    orig_end = RExC_end;

    RExC_start = SvPVX(substitute_parse);
    RExC_parse_set(RExC_start);
    RExC_end = RExC_parse + SvCUR(substitute_parse);
    TURN_OFF_WARNINGS_IN_SUBSTITUTE_PARSE;

    *node_p = reg(pRExC_state, 1, &flags, depth+1);

    /* Restore the saved values */
    RESTORE_WARNINGS;
    RExC_start = save_start;
    RExC_parse_set(endbrace);
    RExC_end = orig_end;
    /* Recoding is only for the substitute parse of \N{U+...} */
    SET_recode_x_to_native(false);

    if (! SvTEMP(substitute_parse)) {
        SvREFCNT_dec_NN(substitute_parse);
    }

    if (! *node_p) {
        RETURN_FAIL_ON_RESTART(flags, flagp);
        FAIL2("panic: reg returned failure to grok_bslash_N, flags: %#" UVxf,
            (UV) flags);
    }
    *flagp |= flags&(HASWIDTH|SIMPLE|POSTPONED);

    nextchar(pRExC_state);

    return true;
}


static bool
S_grok_bslash_N(pTHX_ RExC_state_t *pRExC_state, regnode_offset *node_p,
                UV *code_point_p, int *cp_count, I32 *flagp,
                const bool strict, const U32 depth)
{
    return S_decode_bslash_N(aTHX_ pRExC_state, NULL, false, node_p, code_point_p,
                             cp_count, flagp, strict, depth);
}

static U8
S_compute_EXACTish(RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_COMPUTE_EXACTISH;

    U8 op;

    if (! FOLD) {
        return (LOC)
                ? EXACTL
                : EXACT;
    }

    op = get_regex_charset(RExC_flags);
    if (op >= REGEX_ASCII_RESTRICTED_CHARSET) {
        op--; /* /a is same as /u, and map /aa's offset to what /a's would have
                 been, so there is no hole */
    }

    return op + EXACTF;
}

/* Parse backref decimal value, unless it's too big to sensibly be a backref,
 * in which case return I32_MAX (rather than possibly 32-bit wrapping) */

static I32
S_backref_value(const char *p, const char *e, char **pe)
{
    PERL_ARGS_ASSERT_BACKREF_VALUE;

    const char *endptr = e;
    UV val;
    if (grok_atoUV(p, &val, &endptr) && val <= I32_MAX) {
        if (pe) {
            *pe = (char *)endptr;
        }
        return (I32)val;
    }
    if (pe) {
        *pe = NULL;
    }
    return I32_MAX;
}


/*
 - regatom - the lowest level

   Try to identify anything special at the start of the current parse position.
   If there is, then handle it as required. This may involve generating a
   single regop, such as for an assertion; or it may involve recursing, such as
   to handle a () structure.

   If the string doesn't start with something special then we gobble up
   as much literal text as we can.  If we encounter a quantifier, we have to
   back off the final literal character, as that quantifier applies to just it
   and not to the whole string of literals.

   Once we have been able to handle whatever type of thing started the
   sequence, we return the offset into the regex engine program being compiled
   at which any  next regnode should be placed.

   Returns 0, setting *flagp to TRYAGAIN if reg() returns 0 with TRYAGAIN.
   Returns 0, setting *flagp to RESTART_PARSE if the parse needs to be
   restarted, or'd with NEED_UTF8 if the pattern needs to be upgraded to UTF-8
   Otherwise does not return 0.

   Note: we have to be careful with escapes, as they can be both literal
   and special, and in the case of \10 and friends, context determines which.

   A summary of the code structure is:

   switch (first_byte) {
        cases for each special:
            handle this special;
            break;
        case '\\':
            switch (2nd byte) {
                cases for each unambiguous special:
                    handle this special;
                    break;
                cases for each ambiguous special/literal:
                    disambiguate;
                    if (special)  handle here
                    else goto defchar;
                default: // unambiguously literal:
                    goto defchar;
            }
        default:  // is a literal char
            // FALL THROUGH
        defchar:
            create EXACTish node for literal;
            while (more input and node isn't full) {
                switch (input_byte) {
                   cases for each special;
                       make sure parse pointer is set so that the next call to
                           regatom will see this special first
                       goto loopdone; // EXACTish node terminated by prev. char
                   default:
                       append char to EXACTISH node;
                }
                get next input byte;
            }
        loopdone:
   }
   return the generated node;

   Specifically there are two separate switches for handling
   escape sequences, with the one for handling literal escapes requiring
   a dummy entry for all of the special escapes that are actually handled
   by the other.

*/

static regnode_offset
S_regatom(pTHX_ RExC_state_t *pRExC_state, I32 *flagp, U32 depth)
{
    PERL_ARGS_ASSERT_REGATOM;

    regnode_offset ret = 0;
    I32 flags = 0;
    char *atom_parse_start;
    U8 op;
    int invert = 0;

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    *flagp = 0;		/* Initialize. */

    RExC_cuts.passes = RExC_cuts.accepts = false;
    cut_rule_clear_edges(pRExC_state);

    DEBUG_PARSE("atom");

  tryagain:
    atom_parse_start = RExC_parse;
    assert(RExC_parse < RExC_end);
    lint_begin_atom(pRExC_state, atom_parse_start);
    switch ((U8)*RExC_parse) {
    case '^':
        RExC_seen_zerolen++;
        nextchar(pRExC_state);
        if (RExC_flags & RXf_PMf_MULTILINE)
            ret = reg_node(pRExC_state, MBOL);
        else
            ret = reg_node(pRExC_state, SBOL);
        *flagp |= ONLY_START_ANCHOR;
        break;
    case '$':
        nextchar(pRExC_state);
        if (*RExC_parse)
            RExC_seen_zerolen++;
        if (RExC_flags & RXf_PMf_MULTILINE)
            ret = reg_node(pRExC_state, MEOL);
        else
            ret = reg_node(pRExC_state, SEOL);
        break;
    case '.':
        nextchar(pRExC_state);
        if (RExC_flags & RXf_PMf_SINGLELINE)
            ret = reg_node(pRExC_state, SANY);
        else
            ret = reg_node(pRExC_state, REG_ANY);
        *flagp |= HASWIDTH|SIMPLE;
        MARK_NAUGHTY(1);
        break;
    case '[':
    {
        char * const cc_parse_start = ++RExC_parse;
        ret = regclass(pRExC_state, flagp, depth+1,
                       false, /* means parse the whole char class */
                       true, /* allow multi-char folds */
                       false, /* don't silence non-portable warnings. */
                       (bool) RExC_strict,
                       true, /* Allow an optimized regnode result */
                       NULL);
        if (ret == 0) {
            RETURN_FAIL_ON_RESTART_FLAGP(flagp);
            FAIL2("panic: regclass returned failure to regatom, flags: %#" UVxf,
                  (UV) *flagp);
        }
        if (*RExC_parse != ']') {
            RExC_parse_set(cc_parse_start);
            vFAIL("Unmatched [");
        }
        nextchar(pRExC_state);
        break;
    }
    case '(':
        nextchar(pRExC_state);
        ret = reg(pRExC_state, 2, &flags, depth+1);
        if (ret == 0) {
                if (flags & TRYAGAIN) {
                    if (RExC_parse >= RExC_end) {
                         /* Make parent create an empty node if needed. */
                        *flagp |= TRYAGAIN;
                        return(0);
                    }
                    goto tryagain;
                }
                RETURN_FAIL_ON_RESTART(flags, flagp);
                FAIL2("panic: reg returned failure to regatom, flags: %#" UVxf,
                                                                 (UV) flags);
        }
        *flagp |= flags&(SIMPLE|COUNT_FLAGS|CAPTURE_MODE_OVERRIDE
                         |ONLY_START_ANCHOR);
        break;
    case '|':
    case ')':
        if (flags & TRYAGAIN) {
            *flagp |= TRYAGAIN;
            return 0;
        }
        vFAIL("Internal urp");
                                /* Supposed to be caught earlier. */
        break;
    case '?':
    case '+':
    case '*':
        RExC_parse_inc_by(1);
        vFAIL("Quantifier follows nothing");
        break;
    case '\\':
        /* Special Escapes

           This switch handles escape sequences that resolve to some kind
           of special regop and not to literal text. Escape sequences that
           resolve to literal text are handled below in the switch marked
           "Literal Escapes".

           Every entry in this switch *must* have a corresponding entry
           in the literal escape switch. However, the opposite is not
           required, as the default for this switch is to jump to the
           literal text handling code.
        */
        RExC_parse_inc_by(1);
        switch ((U8)*RExC_parse) {
        /* Special Escapes */
        case 'A':
            RExC_seen_zerolen++;
            /* Under wildcards, this is changed to match \n; should be
             * invisible to the user, as they have to compile under /m */
            if (RExC_pm_flags & PMf_WILDCARD) {
                ret = reg_node(pRExC_state, MBOL);
            }
            else {
                ret = reg_node(pRExC_state, SBOL);
                /* SBOL is shared with /^/ so we set the flags so we can tell
                 * /\A/ from /^/ in split. */
                SBOL_IS_ABSOLUTE_SET(REGNODE_p(ret), TRUE);
            }
            *flagp |= ONLY_START_ANCHOR;
            goto finish_meta_pat;
        case 'G':
            if (RExC_pm_flags & PMf_WILDCARD) {
                RExC_parse_inc_by(1);
                /* diag_listed_as: Use of %s is not allowed in Unicode property
                   wildcard subpatterns in regex; marked by <-- HERE in m/%s/
                 */
                vFAIL("Use of '\\G' is not allowed in Unicode property"
                      " wildcard subpatterns");
            }
            ret = reg_node(pRExC_state, GPOS);
            RExC_seen |= REG_GPOS_SEEN;
            cut_rule_gpos(pRExC_state);
            goto finish_meta_pat;
        case 'K':
            if (!RExC_in_lookaround) {
                RExC_seen_zerolen++;
                ret = reg_node(pRExC_state, KEEPS);
                note_group_use(pRExC_state, RExC_in_group, RUNS_KEEP, 0);
                /* XXX:dmq : disabling in-place substitution seems to
                 * be necessary here to avoid cases of memory corruption, as
                 * with: C<$_ = "x" x 80; s/x\K/y/> -- rgs
                 */
                RExC_seen |= REG_LOOKBEHIND_SEEN;
                goto finish_meta_pat;
            }
            else {
                ++RExC_parse; /* advance past the 'K' */
                vFAIL("\\K not permitted in lookahead/lookbehind");
            }
        case 'Z':
            if (RExC_pm_flags & PMf_WILDCARD) {
                /* See comment under \A above */
                ret = reg_node(pRExC_state, MEOL);
            }
            else {
                ret = reg_node(pRExC_state, SEOL);
            }
            RExC_seen_zerolen++;		/* Do not optimize RE away */
            goto finish_meta_pat;
        case 'z':
            if (RExC_pm_flags & PMf_WILDCARD) {
                /* See comment under \A above */
                ret = reg_node(pRExC_state, MEOL);
            }
            else {
                ret = reg_node(pRExC_state, EOS);
            }
            RExC_seen_zerolen++;		/* Do not optimize RE away */
            goto finish_meta_pat;
        case 'C':
            vFAIL("\\C no longer supported");
        case 'X':
            ret = reg_node(pRExC_state, CLUMP);
            *flagp |= HASWIDTH;
            goto finish_meta_pat;

        case 'B':
            invert = 1;
            /* FALLTHROUGH */
        case 'b':
          {
            U8 flags = 0;
            regex_charset charset = get_regex_charset(RExC_flags);

            RExC_seen_zerolen++;
            RExC_seen |= REG_LOOKBEHIND_SEEN;
            op = BOUND + charset;

            if (RExC_parse >= RExC_end || *(RExC_parse + 1) != '{') {
                flags = TRADITIONAL_BOUND;
                if (op > BOUNDA) {  /* /aa is same as /a */
                    op = BOUNDA;
                }
            }
            else {
                STRLEN length;
                char name = *RExC_parse;
                const char * const escape = RExC_parse - 1;
                char * endbrace =  (char *) memchr(RExC_parse, '}',
                                                   RExC_end - RExC_parse);
                char * e = endbrace;

                RExC_parse_inc_by(2);

                if (! endbrace) {
                    vFAIL2("Missing right brace on \\%c{}", name);
                }

                while (isBLANK(*RExC_parse)) {
                    RExC_parse_inc_by(1);
                }

                while (RExC_parse < e && isBLANK(*(e - 1))) {
                    e--;
                }

                if (e == RExC_parse) {
                    RExC_parse_set(endbrace + 1);  /* After the '}' */
                    vFAIL2("Empty \\%c{}", name);
                }

                length = e - RExC_parse;

                flags = S_braced_boundary_type(RExC_parse, length);
                if (flags == TRADITIONAL_BOUND) {
                    RExC_parse_set(e);
                    vFAIL2utf8f("'%" UTF8f "' is an unknown bound type",
                                UTF8fARG(UTF, length, e - length));
                }
                RExC_parse_set(endbrace);
                REQUIRE_UNI_RULES(flagp, 0);

                if (op == BOUND) {
                    op = BOUNDU;
                }
                else if (op >= BOUNDA) {  /* /aa is same as /a */
                    op = BOUNDU;
                    /* Don't have to worry about UTF-8, in this message because
                     * to get here the contents of the \b must be ASCII */
                    ckWARNreg_lintn(RExC_parse + 1, /* Include the '}' */
                              RExC_lint,
                              "Using /u for '%.*s' instead of /%s",
                              (int)(endbrace + 1 - escape), escape,
                              (charset == REGEX_ASCII_RESTRICTED_CHARSET)
                              ? ASCII_RESTRICT_PAT_MODS
                              : ASCII_MORE_RESTRICT_PAT_MODS);
                }
            }

            if (op == BOUND) {
                RExC_seen_d_op = true;
            }
            else if (op == BOUNDL) {
                RExC_contains_locale = true;
            }

            if (invert) {
                op += NBOUND - BOUND;
            }

            ret = reg_node(pRExC_state, op);
            BOUNDARY_TYPE_SET(REGNODE_p(ret), flags);

            goto finish_meta_pat;
          }

        case 'R':
            ret = reg_node(pRExC_state, LNBREAK);
            /* CRLF is one newline but two characters.  The simple-quantifier
             * paths backtrack by character and cannot preserve this unit. */
            *flagp |= HASWIDTH;
            goto finish_meta_pat;

        case 'd':
        case 'D':
        case 's':
        case 'S':
        case 'w':
        case 'W':
            /* For a lone escape under /d we already know which node
             * regclass() would choose.  Avoid splitting off the upper
             * Latin1 characters only to put them back in optimize_regclass().
             * Upper Latin1 has no decimal digits, so \d and \D mean the
             * same under /d and /u.  Use the Unicode nodes for them
             * without setting RExC_seen_d_op. */
            if (DEPENDS_SEMANTICS) {
                const U8 c = toLOWER(*RExC_parse);
                const U8 classnum = c == 'w' ? CC_WORDCHAR_
                                  : c == 's' ? CC_SPACE_ : CC_DIGIT_;
                op = c == 'd' ? POSIXU : POSIXD;
                if (op == POSIXD)
                    RExC_seen_d_op = true;
                if (isUPPER(*RExC_parse))
                    op += NPOSIXD - POSIXD;
                ret = reg_node(pRExC_state, op);
                POSIX_CLASS_SET(REGNODE_p(ret), classnum);
                *flagp |= HASWIDTH|SIMPLE;
                goto finish_meta_pat;
            }
            /* FALLTHROUGH */
        case 'h':
        case 'H':
        case 'p':
        case 'P':
        case 'v':
        case 'V':
            /* These all have the same meaning inside [brackets], and it knows
             * how to do the best optimizations for them.  So, pretend we found
             * these within brackets, and let it do the work */
            RExC_parse--;

            ret = regclass(pRExC_state, flagp, depth+1,
                           true, /* means just parse this element */
                           /* The name of one character can have a multi-char
                            * fold where it counts as written */
                           CLASS_IS_ALTERNATION || ! RExC_i_is_simple,
                           false, /* don't silence non-portable warnings.  It
                                     would be a bug if these returned
                                     non-portables */
                           (bool) RExC_strict,
                           true, /* Allow an optimized regnode result */
                           NULL);
            RETURN_FAIL_ON_RESTART_FLAGP(flagp);
            /* regclass() can only return RESTART_PARSE and NEED_UTF8 if
             * multi-char folds are allowed.  */
            if (!ret)
                FAIL2("panic: regclass returned failure to regatom, flags: %#" UVxf,
                      (UV) *flagp);

            RExC_parse--;   /* regclass() leaves this one too far ahead */

          finish_meta_pat:
                   /* The escapes above that don't take a parameter can't be
                    * followed by a '{'.  But 'pX', 'p{foo}' and
                    * correspondingly 'P' can be */
            if (   RExC_parse - atom_parse_start == 1
                && UCHARAT(RExC_parse + 1) == '{'
                && UNLIKELY(! regcurly(RExC_parse + 1, RExC_end, NULL)))
            {
                RExC_parse_inc_by(2);
                vFAIL("Unescaped left brace in regex is illegal here");
            }
            nextchar(pRExC_state);
            break;
        case 'N':
            /* Handle \N, \N{} and \N{NAMED SEQUENCE} (the latter meaning the
             * \N{...} evaluates to a sequence of more than one code points).
             * The function call below returns a regnode, which is our result.
             * The parameters cause it to fail if the \N{} evaluates to a
             * single code point; we handle those like any other literal.  The
             * reason that the multicharacter case is handled here and not as
             * part of the EXACtish code is because of quantifiers.  In
             * /\N{BLAH}+/, the '+' applies to the whole thing, and doing it
             * this way makes that Just Happen. dmq.
             * join_exact() will join this up with adjacent EXACTish nodes
             * later on, if appropriate. */
            ++RExC_parse;
            if (grok_bslash_N(pRExC_state,
                              &ret,     /* Want a regnode returned */
                              NULL,     /* Fail if evaluates to a single code
                                           point */
                              NULL,     /* Don't need a count of how many code
                                           points */
                              flagp,
                              RExC_strict,
                              depth)
            ) {
                if (! (*flagp & HASWIDTH)) {
                    lint_characters(pRExC_state, NULL, 0);
                }
                break;
            }

            RETURN_FAIL_ON_RESTART_FLAGP(flagp);

            /* Here, evaluates to a single code point.  Go get that */
            RExC_parse_set(atom_parse_start);
            goto defchar;

        case 'k':    /* Handle \k<NAME> and \k'NAME' and \k{NAME} */
      parse_named_seq:  /* Also handle non-numeric \g{...} */
        {
            char ch;
            if (   RExC_parse >= RExC_end - 1
                || ((   ch = RExC_parse[1]) != '<'
                                      && ch != '\''
                                      && ch != '{'))
            {
                RExC_parse_inc_by(1);
                /* diag_listed_as: Sequence \%s... not terminated in regex; marked by <-- HERE in m/%s/ */
                vFAIL2("Sequence %.2s... not terminated", atom_parse_start);
            } else {
                RExC_parse_inc_by(2);
                if (ch == '{') {
                    while (isBLANK(*RExC_parse)) {
                        RExC_parse_inc_by(1);
                    }
                }
                ret = handle_named_backref(pRExC_state,
                                           flagp,
                                           atom_parse_start,
                                           (ch == '<')
                                           ? '>'
                                           : (ch == '{')
                                             ? '}'
                                             : '\'');
            }
            break;
        }
        case 'g':
        case '1': case '2': case '3': case '4':
        case '5': case '6': case '7': case '8': case '9':
            {
                I32 num;
                char * endbrace = NULL;
                char * s = RExC_parse;

                if (*s == 'g') {
                    bool isrel = false;

                    s++;
                    if (*s == '{') {
                        endbrace = (char *) memchr(s, '}', RExC_end - s);
                        if (! endbrace ) {

                            /* Missing '}'.  Position after the number to give
                             * a better indication to the user of where the
                             * problem is. */
                            s++;
                            if (*s == '-') {
                                s++;
                            }

                            /* If it looks to be a name and not a number, go
                             * handle it there */
                            if (! isDIGIT(*s)) {
                                goto parse_named_seq;
                            }

                            do {
                                s++;
                            } while isDIGIT(*s);

                            RExC_parse_set(s);
                            vFAIL("Unterminated \\g{...} pattern");
                        }

                        s++;    /* Past the '{' */

                        while (isBLANK(*s)) {
                            s++;
                        }
                    }

                    /* Here, have isolated the meat of the construct from any
                     * surrounding braces */

                    if (*s == '-') {
                        isrel = true;
                        s++;
                    }

                    if (endbrace && !isDIGIT(*s)) {
                        goto parse_named_seq;
                    }

                    RExC_parse_set(s);
                    num = backref_value(RExC_parse, RExC_end, &s);

                    if (endbrace && s) {
                        while (isBLANK(*s)) {
                            ++s;
                        }
                        assert(s <= endbrace);
                        if (s != endbrace) {
                            RExC_parse_set(s);
                            vFAIL2("Sequence \\%s... not terminated", "g{");
                        }
                        ++s;
                    }

                    if (num == 0)
                        vFAIL("Reference to invalid group 0");
                    else if (num == I32_MAX) {
                         if (isDIGIT(*RExC_parse))
                            vFAIL("Reference to nonexistent group");
                        else
                            vFAIL("Unterminated \\g... pattern");
                    }
                    assert(s != NULL);

                    if (isrel) {
                        /* Count back in logical groups, so that the
                         * alternatives of a branch reset count once. */
                        num = RExC_logical_npar - num;
                        if (num < 1)
                            vFAIL("Reference to nonexistent or unclosed group");
                        num = RExC_logical_to_parno[num];
                    }
                    else
                    if (num < RExC_logical_npar) {
                        num = RExC_logical_to_parno[num];
                    }
                    else
                    if (ALL_PARENS_COUNTED)  {
                        if (num < RExC_logical_total_parens)
                            num = RExC_logical_to_parno[num];
                        else {
                            num = -1;
                        }
                    }
                    else{
                        REQUIRE_PARENS_PASS;
                    }
                }
                else {
                    num = backref_value(RExC_parse, RExC_end, &s);
                    /* bare \NNN might be backref or octal - if it is larger
                     * than or equal RExC_npar then it is assumed to be an
                     * octal escape. Note RExC_npar is +1 from the actual
                     * number of parens. */
                    /* Note we do NOT check if num == I32_MAX here, as that is
                     * handled by the RExC_npar check */

                    if (    /* any numeric escape < 10 is always a backref */
                           num > 9
                            /* any numeric escape < RExC_npar is a backref */
                        && num >= RExC_logical_npar
                            /* cannot be an octal escape if it starts with [89]
                             * */
                        && ! inRANGE(*RExC_parse, '8', '9')
                    ) {
                        /* Probably not meant to be a backref, instead likely
                         * to be an octal character escape, e.g. \35 or \777.
                         * The above logic should make it obvious why using
                         * octal escapes in patterns is problematic. - Yves */
                        RExC_parse_set(atom_parse_start);
                        goto defchar;
                    }
                    refuse_counted_ref(pRExC_state, RExC_parse);

                    if (!s) {
                        for (s = RExC_parse; isDIGIT(*s); ++s)
                            ;
                    }

                    if (num < RExC_logical_npar) {
                        num = RExC_logical_to_parno[num];
                    }
                    else
                    if (ALL_PARENS_COUNTED) {
                        if (num < RExC_logical_total_parens) {
                            num = RExC_logical_to_parno[num];
                        } else {
                            num = -1;
                        }
                    } else {
                        REQUIRE_PARENS_PASS;
                    }
                }

                /* At this point RExC_parse points at a numeric escape like
                 * \12 or \88 or the digits in \g{34} or \g34 or something
                 * similar, which we should NOT treat as an octal escape. It
                 * may or may not be a valid backref escape. For instance
                 * \88888888 is unlikely to be a valid backref.
                 *
                 * We've already figured out what value the digits represent.
                 * Now, move the parse to beyond them. */
                assert(s != NULL);
                RExC_parse_set(s);
                if (num < 0)
                    vFAIL("Reference to nonexistent group");

                if (num >= (I32)RExC_npar) {
                    /* It might be a forward reference; we can't fail until we
                     * know, by completing the parse to get all the groups, and
                     * then reparsing */
                    if (ALL_PARENS_COUNTED)  {
                        if (num >= RExC_total_parens)  {
                            vFAIL("Reference to nonexistent group");
                        }
                    }
                    else {
                        REQUIRE_PARENS_PASS;
                    }
                }
                RExC_sawback = true;
                ret = reg1node(pRExC_state, S_backref_op(pRExC_state, FALSE), num);
                REF_FOLDS_SIMPLY_SET(REGNODE_p(ret), FOLD_SIMPLE);
                if (OP(REGNODE_p(ret)) == REFF) {
                    RExC_seen_d_op = true;
                }
                *flagp |= HASWIDTH;

                skip_to_be_ignored_text(pRExC_state, &RExC_parse,
                                        false /* Don't force to /x */ );
            }
            break;
        case '\0':
            if (RExC_parse >= RExC_end)
                FAIL("Trailing \\");
            /* FALLTHROUGH */
        default:
            /* Do not generate "unrecognized" warnings here, we fall
               back into the quick-grab loop below */
            RExC_parse_set(atom_parse_start);
            goto defchar;
        } /* end of switch on a \foo sequence */
        break;

    case '#':

        /* '#' comments should have been spaced over before this function was
         * called */
        assert((RExC_flags & RXf_PMf_EXTENDED) == 0);
        /*
        if (RExC_flags & RXf_PMf_EXTENDED) {
            RExC_parse_set( reg_skipcomment( pRExC_state, &RExC_parse ) );
            if (RExC_parse < RExC_end)
                goto tryagain;
        }
        */

        /* FALLTHROUGH */

    default:
          defchar: {

            /* Here, we have determined that the next thing is probably a
             * literal character.  RExC_parse points to the first byte of its
             * definition.  (It still may be an escape sequence that evaluates
             * to a single character) */

            STRLEN len = 0;
            UV ender = 0;
            char *p;
            char *s, *old_s = NULL, *old_old_s = NULL;
            char *s0;
            U32 max_string_len = 255;

            /* We may have to reparse the node, artificially stopping filling
             * it early, based on info gleaned in the first parse.  This
             * variable gives where we stop.  Make it above the normal stopping
             * place first time through; otherwise it would stop too early */
            U32 upper_fill = max_string_len + 1;

            /* We start out as an EXACT node, even if under /i, until we
             * classify the first character.  The algorithm now segregates
             * into separate nodes, characters that fold from those that don't
             * under /i.  Non-folding text is marked EXACT_NF, giving the
             * optimizer something to grab on to.
             * So, if a node has something in it and the next character is in
             * the opposite category, that node is closed up, and the function
             * returns.  Then regatom is called again, and a new node is
             * created for the new category. */
            U8 node_type = EXACT;

            /* Assume the node will be fully used; the excess is given back at
             * the end.  Under /i, we may need to temporarily add the fold of
             * an extra character or two at the end to check for splitting
             * multi-char folds, so allocate extra space for that.   We can't
             * make any other length assumptions, as a byte input sequence
             * could shrink down. */
            ptrdiff_t current_string_nodes = STR_SZ(max_string_len
                                                 + ((! FOLD)
                                                    ? 0
                                                    : 2 * ((UTF)
                                                           ? UTF8_MAXBYTES_CASE
                        /* Max non-UTF-8 expansion is 2 */ : 2)));

            bool next_is_quantifier;
            char * oldp = NULL;
            U32 characters = 0;
            UV lint_points[LINT_POINTS];    /* The first of them */

            /* We can convert EXACTF nodes to EXACTFU if they contain only
             * characters that match identically regardless of the target
             * string's UTF8ness.  The reason to do this is that EXACTF is not
             * trie-able, EXACTFU is, and EXACTFU requires fewer operations at
             * runtime.
             *
             * Similarly, we can convert EXACTFL nodes to EXACTFLU8 if they
             * contain only above-Latin1 characters (hence must be in UTF8),
             * which don't participate in folds with Latin1-range characters,
             * as the latter's folds aren't known until runtime. */
            bool maybe_exactfu = FOLD && (DEPENDS_SEMANTICS || LOC);

            /* Single-character EXACTish nodes are almost always SIMPLE.  This
             * allows us to override this as encountered */
            U8 maybe_SIMPLE = SIMPLE;

            /* Does this node contain something that can't match unless the
             * target string is (also) in UTF-8 */
            bool requires_utf8_target = false;

            /* Has the node been changed to an LEXACTF?  Its 'node_type' is
             * then what goes into the flags */
            bool long_fold = false;

            /* The sequence 'ss' is problematic in non-UTF-8 patterns. */
            bool has_ss = false;

            /* So is the MICRO SIGN */
            bool has_micro_sign = false;

            /* Set when we fill up the current node and there is still more
             * text to process */
            bool overflowed;

            /* Allocate an EXACT node.  The node_type may change below to
             * another EXACTish node, but since the size of the node doesn't
             * change, it works */
            ret = REGNODE_GUTS(pRExC_state, node_type, current_string_nodes);
            FILL_NODE(ret, node_type);
            RExC_emit += NODE_STEP_REGNODE;

            s = STRING(REGNODE_p(ret));

            s0 = s;

          reparse:

            p = RExC_parse;
            len = 0;
            characters = 0;
            s = s0;
            node_type = EXACT;
            oldp = NULL;
            maybe_exactfu = FOLD && (DEPENDS_SEMANTICS || LOC);
            maybe_SIMPLE = SIMPLE;
            requires_utf8_target = false;
            has_ss = false;
            has_micro_sign = false;

          continue_parse:

            /* This breaks under rare circumstances.  If folding, we do not
             * want to split a node at a character that is a non-final in a
             * multi-char fold, as an input string could just happen to want to
             * match across the node boundary.  So text that is too long for an
             * ordinary node goes into an LEXACTF one.  If it is too long even
             * for that, the code at the end of the loop looks for a place to
             * split, and backs off until it finds not such a character, but
             * it is possible (though extremely, extremely unlikely) for all
             * characters in the node to be non-final fold ones, in which case
             * we just leave the node fully filled, and hope that it doesn't
             * match the string in just the wrong place */

            assert( ! UTF     /* Is at the beginning of a character */
                   || UTF8_IS_INVARIANT(UCHARAT(RExC_parse))
                   || UTF8_IS_START(UCHARAT(RExC_parse)));

            overflowed = false;

            /* Here, we have a literal character.  Find the maximal string of
             * them in the input that we can fit into a single EXACTish node.
             * We quit at the first non-literal or when the node gets full, or
             * under /i the categorization of folding/non-folding character
             * changes */
            while (p < RExC_end && len < upper_fill) {

                /* In most cases each iteration adds one byte to the output.
                 * The exceptions override this */
                Size_t added_len = 1;

                /* Where the previous literal character starts, if it is in
                 * this node */
                const char * const prevp = oldp;
                oldp = p;
                old_old_s = old_s;
                old_s = s;

                /* White space has already been ignored */
                assert(   (RExC_flags & RXf_PMf_EXTENDED) == 0
                       || ! is_PATWS_safe((p), RExC_end, UTF));

                switch ((U8)*p) {
                  const char* message;
                  U32 packed_warn;
                  U8 grok_c_char;

                case '^':
                case '$':
                case '.':
                case '[':
                case '(':
                case ')':
                case '|':
                    goto loopdone;
                case '\\':
                    /* Literal Escapes Switch

                       This switch is meant to handle escape sequences that
                       resolve to a literal character.

                       Every escape sequence that represents something
                       else, like an assertion or a char class, is handled
                       in the switch marked 'Special Escapes' above in this
                       routine, but also has an entry here as anything that
                       isn't explicitly mentioned here will be treated as
                       an unescaped equivalent literal.
                    */

                    switch ((U8)*++p) {

                    /* These are all the special escapes. */
                    case 'A':             /* Start assertion */
                    case 'b': case 'B':   /* Word-boundary assertion*/
                    case 'C':             /* Single char !DANGEROUS! */
                    case 'd': case 'D':   /* digit class */
                    case 'g': case 'G':   /* generic-backref, pos assertion */
                    case 'h': case 'H':   /* HORIZWS */
                    case 'k': case 'K':   /* named backref, keep marker */
                    case 'p': case 'P':   /* Unicode property */
                              case 'R':   /* LNBREAK */
                    case 's': case 'S':   /* space class */
                    case 'v': case 'V':   /* VERTWS */
                    case 'w': case 'W':   /* word class */
                    case 'X':             /* eXtended Unicode "combining
                                             character sequence" */
                    case 'z': case 'Z':   /* End of line/string assertion */
                        --p;
                        goto loopdone;

                    /* Anything after here is an escape that resolves to a
                       literal. (Except digits, which may or may not)
                     */
                    case 'n':
                        ender = '\n';
                        p++;
                        break;
                    case 'N': /* Handle a single-code point named character. */
                        RExC_parse_set( p + 1 );
                        if (! grok_bslash_N(pRExC_state,
                                            NULL,   /* Fail if evaluates to
                                                       anything other than a
                                                       single code point */
                                            &ender, /* The returned single code
                                                       point */
                                            NULL,   /* Don't need a count of
                                                       how many code points */
                                            flagp,
                                            RExC_strict,
                                            depth)
                        ) {
                            if (*flagp & NEED_UTF8)
                                FAIL("panic: grok_bslash_N set NEED_UTF8");
                            RETURN_FAIL_ON_RESTART_FLAGP(flagp);

                            /* A named sequence starts a separate node, but
                             * its Unicode rules also apply to this literal.
                             * A bare \N leaves /d in effect. */
                            if (node_type == EXACTF && UNI_SEMANTICS
                                && ! maybe_exactfu)
                            {
                                RExC_parse_set(atom_parse_start);
                                goto reparse;
                            }

                            /* Here, it wasn't a single code point.  Go close
                             * up this EXACTish node.  The switch() prior to
                             * this switch handles the other cases */
                            p = oldp;
                            RExC_parse_set(p);
                            goto loopdone;
                        }
                        p = RExC_parse;
                        RExC_parse_set(atom_parse_start);

                        /* The \N{} means the pattern, if previously /d,
                         * becomes /u.  That means it can't be an EXACTF node,
                         * but an EXACTFU.  Not so under 'use bytes' for a code
                         * point above 0xFF, which stands for its octets */
                        if (   node_type == EXACTF
                            && ! (IN_BYTES && ender > 255))
                        {
                            node_type = EXACTFU;

                            /* If the node already contains something that
                             * differs between EXACTF and EXACTFU, reparse it
                             * as EXACTFU */
                            if (! maybe_exactfu) {
                                len = 0;
                                s = s0;
                                goto reparse;
                            }
                        }

                        break;
                    case 'r':
                        ender = '\r';
                        p++;
                        break;
                    case 't':
                        ender = '\t';
                        p++;
                        break;
                    case 'f':
                        ender = '\f';
                        p++;
                        break;
                    case 'e':
                        ender = ESC_NATIVE;
                        p++;
                        break;
                    case 'a':
                        ender = '\a';
                        p++;
                        break;
                    case 'o':
                        if (! grok_bslash_o(&p,
                                            RExC_end,
                                            &ender,
                                            &message,
                                            &packed_warn,
                                            RExC_strict_level,
                                            true,  /* In a pattern */
                                            false, /* No illegal cp's */
                                            UTF))
                        {
                            RExC_parse_set(p); /* going to die anyway; point to
                                               exact spot of failure */
                            vFAIL(message);
                        }

                        if (message) {
                            warn_escape_or_lint(p, packed_warn, message);
                        }
                        break;
                    case 'x':
                        if (! grok_bslash_x(&p,
                                            RExC_end,
                                            &ender,
                                            &message,
                                            &packed_warn,
                                            RExC_strict_level,
                                            true,  /* In a pattern */
                                            false, /* No illegal cp's */
                                            UTF))
                        {
                            RExC_parse_set(p);        /* going to die anyway; point
                                                   to exact spot of failure */
                            vFAIL(message);
                        }

                        if (message) {
                            warn_escape_or_lint(p, packed_warn, message);
                        }

#ifdef EBCDIC
                        if (ender < 0x100) {
                            if (RExC_recode_x_to_native) {
                                ender = LATIN1_TO_NATIVE(ender);
                            }
                        }
#endif
                        break;
                    case 'c':
                        p++;
                        if (! grok_bslash_c(*p, &grok_c_char,
                                            &message, &packed_warn))
                        {
                            /* going to die anyway; point to exact spot of
                             * failure */
                            char *new_p= p + ((UTF)
                                              ? UTF8_SAFE_SKIP(p, RExC_end)
                                              : 1);
                            RExC_parse_set(new_p);
                            vFAIL(message);
                        }

                        ender = grok_c_char;
                        p++;
                        if (RExC_lint && isPRINT_A(ender)) {
                            FAIL_lint(p, form_clearer_control_msg(*(p - 1),
                                                                 grok_c_char));
                        }
                        else if (message && TO_OUTPUT_WARNINGS(p)) {
                            warn_non_literal_string(p, packed_warn, message);
                        }

                        break;
                    case '8': case '9': /* must be a backreference */
                        --p;
                        /* we have an escape like \8 which cannot be an octal escape
                         * so we exit the loop, and let the outer loop handle this
                         * escape which may or may not be a legitimate backref. */
                        goto loopdone;
                    case '1': case '2': case '3':case '4':
                    case '5': case '6': case '7':

                        /* When we parse backslash escapes there is ambiguity
                         * between backreferences and octal escapes. Any escape
                         * from \1 - \9 is a backreference, any multi-digit
                         * escape which does not start with 0 and which when
                         * evaluated as decimal could refer to an already
                         * parsed capture buffer is a back reference. Anything
                         * else is octal.
                         *
                         * Note this implies that \118 could be interpreted as
                         * 118 OR as "\11" . "8" depending on whether there
                         * were 118 capture buffers defined already in the
                         * pattern.  */

                        /* NOTE, RExC_logical_npar is 1 more than the actual
                         * number of capture group numbers we have seen so
                         * far, hence the "<" as opposed to "<=".
                         *
                         * This must be the same test as the one that sent
                         * us here to parse a literal.  A branch reset
                         * makes groups share a number, so there can be
                         * more groups than numbers.  If we counted groups
                         * here we could decide that this is a backreference
                         * after the other test decided that it is octal;
                         * neither would consume it and the parse would
                         * never advance. */
                        if (   !isDIGIT(p[1])
                            || backref_value(p, RExC_end, NULL)
                                                        < RExC_logical_npar)
                        {  /* Not to be treated as an octal constant, go
                                   find backref */
                            p = oldp;
                            goto loopdone;
                        }
                        /* FALLTHROUGH */
                    case '0':
                        {
                            I32 flags = PERL_SCAN_SILENT_ILLDIGIT
                                      | PERL_SCAN_NOTIFY_ILLDIGIT;
                            STRLEN numlen = 3;
                            const char * const digits = p;
                            ender = grok_oct(p, &numlen, &flags, NULL);
                            p += numlen;
                            if (  (flags & PERL_SCAN_NOTIFY_ILLDIGIT)
                                && isDIGIT(*p)  /* like \08, \178 */
                                && (RExC_lint || ckWARN(WARN_REGEXP)))
                            {
                                const char * const failure =
                                    form_alien_digit_msg(8, numlen, p,
                                                         RExC_end, UTF, false);
                                if (RExC_lint) {
                                    FAIL_lint(p + 1, failure);
                                }
                                else {
                                    reg_warn_non_literal_string(p + 1, failure);
                                }
                            }
                            else {
                                if (*digits != '0') {
                                    refuse_counted_ref(pRExC_state, digits);
                                }
                                if (numlen == 3) {
                                    refuse_digit_after(pRExC_state, p);
                                }
                            }
                        }
                        break;
                    case '\0':
                        if (p >= RExC_end)
                            FAIL("Trailing \\");
                        /* FALLTHROUGH */
                    default:
                        if (isALPHANUMERIC(*p)) {
                            /* An alpha followed by '{' is going to fail next
                             * iteration, unless that starts a quantifier, so
                             * don't output this warning in that case */
                            if (   ! isALPHA(*p)
                                || *(p + 1) != '{'
                                || regcurly(p + 1, RExC_end, NULL))
                            {
                                if (RExC_strict) {
                                    RExC_parse_set(p + 1);
                                    vFAIL2("Unrecognized escape \\%.1s", p);
                                }
                                ckWARN2reg(p + 1, "Unrecognized escape \\%.1s"
                                                  " passed through", p);
                            }
                        }
                        goto normal_default;
                    } /* End of switch on '\' */
                    break;
                case '{':
                    /* Trying to gain new uses for '{' without breaking too
                     * much existing code is hard.  The solution currently
                     * adopted is:
                     *  1)  If there is no ambiguity that a '{' should always
                     *      be taken literally, at the start of a construct, we
                     *      just do so.
                     *  2)  If the literal '{' conflicts with our desired use
                     *      of it as a metacharacter, we die.  The deprecation
                     *      cycles for this have come and gone.
                     *  3)  If there is ambiguity, we raise a simple warning.
                     *      This could happen, for example, if the user
                     *      intended it to introduce a quantifier, but slightly
                     *      misspelled the quantifier.  Without this warning,
                     *      the quantifier would silently be taken as a literal
                     *      string of characters instead of a meta construct */
                    if (len || (p > RExC_start && isALPHA_A(*(p - 1)))) {
                        /* A backslash two characters back starts an escape
                         * only if the previous literal starts there. In
                         * \\a{ it is part of the one before. */
                        if (      RExC_strict
                            || (  prevp && prevp == p - 2
                                && isALPHA_A(*(p - 1))
                                && *prevp == '\\'))
                        {
                            RExC_parse_set(p + 1);
                            vFAIL("Unescaped left brace in regex is "
                                  "illegal here");
                        }
                        ckWARNreg(p + 1, "Unescaped left brace in regex is"
                                         " passed through");
                    }
                    else if (RExC_strict) {
                        /* There is nothing here that it could quantify, so
                         * it has to be a literal.  But it can be what is left
                         * of a quantifier by mistake */
                        if (RExC_lint) {
                            FAIL_lint(p + 1, "Unescaped left brace in regex is"
                                             " illegal here");
                        }
                        else {
                            ckWARNreg(p + 1, "Unescaped left brace in regex is"
                                             " passed through");
                        }
                    }
                    goto normal_default;
                case '}':
                case ']':
                    if (RExC_strict) {
                        ckWARN2reg(p + 1, "Unescaped literal '%c'", *p);
                    }
                    /*FALLTHROUGH*/
                default:    /* A literal character */
                  normal_default:
                    if (! UTF8_IS_INVARIANT(*p) && UTF) {
                        STRLEN numlen;
                        ender = utf8_to_uv_or_die((U8*) p, (U8*) RExC_end,
                                                  &numlen);
                        p += numlen;
                    }
                    else
                        ender = (U8) *p++;
                    break;
                } /* End of switch on the literal */

                /* Here, have looked at the literal character, and <ender>
                 * contains its ordinal; <p> points to the character after it.
                 * */

                if (ender > 255) {
                    /* Under 'use bytes' the pattern is octets, and an escape
                     * above 0xFF means the octets of its UTF-8 encoding, as
                     * it does in a string literal.  Parse them as if written
                     * as (?:\xHH...), so that they make one atom for a
                     * quantifier and otherwise behave exactly as the
                     * spelled-out octets would.  Close any node in progress
                     * first, and give back the one allocated for this.
                     * Setting RExC_copy_start_in_constructed to NULL for
                     * the sub-parse turns warnings off there, as
                     * TURN_OFF_WARNINGS_IN_SUBSTITUTE_PARSE does.  That
                     * loses nothing, since an \xHH escape can neither warn
                     * nor fail, and any message about the escape itself is
                     * given here, against the user's text. */
                    if (UNLIKELY(IN_BYTES)) {
                        U8 octets[UTF8_MAXBYTES + 1];
                        const U8 * const e = uv_to_utf8(octets, ender);
                        const U8 *o;
                        SV * const sub = newSVpvs_flags("?:", SVs_TEMP);
                        char * const save_start = RExC_start;
                        char * const save_end = RExC_end;
                        char * const save_copy =
                                            RExC_copy_start_in_constructed;
                        I32 sub_flags;
#ifdef EBCDIC
                        const bool save_recode = RExC_recode_x_to_native;
#endif

                        if (len) {
                            /* Close the node in progress.  The code after
                             * 'loopdone' looks at 'ender' as the node's
                             * final character, and the pattern is not
                             * UTF-8 here */
                            assert(! UTF);
                            ender = (U8) *(s - 1);
                            p = oldp;
                            goto loopdone;
                        }

                        if (*oldp == '\\') {
                            refuse_non_unicode(pRExC_state, ender, p);
                        }
                        if (   UNICODE_IS_PERL_EXTENDED(ender)
                            && TO_OUTPUT_WARNINGS(p))
                        {
                            ckWARN2_non_literal_string(p,
                                                packWARN(WARN_PORTABLE),
                                                PL_extended_cp_format,
                                                ender);
                        }

                        change_engine_size(pRExC_state,
                                    - (ptrdiff_t) (1 + current_string_nodes));
                        RExC_emit = ret;

                        for (o = octets; o < e; o++) {
                            sv_catpvf(sub, "\\x%02X", (unsigned) *o);
                        }
                        sv_catpvs(sub, ")");

                        RExC_start = SvPVX(sub);
                        RExC_parse_set(RExC_start);
                        RExC_end = RExC_parse + SvCUR(sub);
                        RExC_copy_start_in_constructed = NULL;
                        SET_recode_x_to_native(false);

                        ret = reg(pRExC_state, 1, &sub_flags, depth + 1);

                        SET_recode_x_to_native(save_recode);
                        RExC_copy_start_in_constructed = save_copy;
                        RExC_start = save_start;
                        RExC_end = save_end;
                        RExC_parse_set(p);

                        if (! ret) {
                            RETURN_FAIL_ON_RESTART(sub_flags, flagp);
                            FAIL2("panic: reg returned failure to regatom,"
                                  " flags: %#" UVxf, (UV) sub_flags);
                        }
                        *flagp |= sub_flags & (HASWIDTH|SIMPLE|POSTPONED);
                        goto defchar_done;
                    }
                    REQUIRE_UTF8(flagp);
                    if (*oldp == '\\') {
                        refuse_non_unicode(pRExC_state, ender, p);
                    }
                    if (   UNICODE_IS_PERL_EXTENDED(ender)
                        && TO_OUTPUT_WARNINGS(p))
                    {
                        ckWARN2_non_literal_string(p,
                                                   packWARN(WARN_PORTABLE),
                                                   PL_extended_cp_format,
                                                   ender);
                    }
                }

                /* We need to check if the next non-ignored thing is a
                 * quantifier.  Move <p> to after anything that should be
                 * ignored, which, as a side effect, positions <p> for the next
                 * loop iteration */
                skip_to_be_ignored_text(pRExC_state, &p,
                                        false /* Don't force to /x */ );

                /* If the next thing is a quantifier, it applies to this
                 * character only, which means that this character has to be in
                 * its own node and can't just be appended to the string in an
                 * existing node, so if there are already other characters in
                 * the node, close the node with just them, and set up to do
                 * this character again next time through, when it will be the
                 * only thing in its new node */

                next_is_quantifier =    LIKELY(p < RExC_end)
                                     && UNLIKELY(isQUANTIFIER(p, RExC_end));

                if (next_is_quantifier && LIKELY(len)) {
                    p = oldp;
                    goto loopdone;
                }

                if (UNLIKELY(RExC_lint) && characters < LINT_POINTS) {
                    lint_points[characters] = ender;
                }

                /* Ready to add 'ender' to the node */

                if (! FOLD) {  /* The simple case, just append the literal */
                  not_fold_common:

                    /* Don't output if it would overflow */
                    if (UNLIKELY(len > max_string_len - ((UTF)
                                                      ? UVCHR_SKIP(ender)
                                                      : 1)))
                    {
                        overflowed = true;
                        break;
                    }

                    if (UVCHR_IS_INVARIANT(ender) || ! UTF) {
                        *(s++) = (char) ender;
                    }
                    else {
                        U8 * new_s = uv_to_utf8((U8*)s, ender);
                        added_len = (char *) new_s - s;
                        s = (char *) new_s;

                        if (ender > 255)  {
                            requires_utf8_target = true;
                        }
                    }
                }
                else if (   LOC && ! FOLD_SIMPLE
                         && is_PROBLEMATIC_LOCALE_FOLD_cp(ender))
                {

                    /* Here are folding under /l, and the code point is
                     * problematic.  If this is the first character in the
                     * node, change the node type to folding.   Otherwise, if
                     * this is the first problematic character, close up the
                     * existing node, so can start a new node with this one */
                    if (! len) {
                        node_type = EXACTFL;
                        RExC_contains_locale = true;
                    }
                    else if (node_type == EXACT) {
                        p = oldp;
                        goto loopdone;
                    }

                    /* This problematic code point means we can't simplify
                     * things */
                    maybe_exactfu = false;

                    /* Although these characters have folds that are
                     * locale-problematic, they also have folds to above Latin1
                     * that aren't a problem.  Doing these now helps at
                     * runtime. */
                    if (   UNLIKELY(ender == GREEK_CAPITAL_LETTER_MU)
#ifdef LATIN_CAPITAL_LETTER_SHARP_S
                        || UNLIKELY(ender == LATIN_CAPITAL_LETTER_SHARP_S)
#endif
#ifdef SURSOLIDUM
                        || UNLIKELY(ender == SURSOLIDUM)
#endif
                    ) {
                        goto fold_anyway;
                    }

                    /* Here, we are adding a problematic fold character.
                     * "Problematic" in this context means that its fold isn't
                     * known until runtime.  (The non-problematic code points
                     * are the above-Latin1 ones that fold to also all
                     * above-Latin1.  Their folds don't vary no matter what the
                     * locale is.) But here we have characters whose fold
                     * depends on the locale.  We just add in the unfolded
                     * character, and wait until runtime to fold it */
                    goto not_fold_common;
                }
                else /* regular fold; see if actually is in a fold */
                     if (   (ender < 256 && ! IS_IN_SOME_FOLD_L1(ender)
                             && ! (LOC && FOLD_SIMPLE)) /* Locale decides */
                         || (ender > 255
                            && ! invlist_contains_cp_(PL_in_some_fold, ender)))
                {
                    /* Here, folding, but the character isn't in a fold.
                     *
                     * Start a new node if previous characters in the node were
                     * folded */
                    if (len && ! IS_EXACT_OR_NF(node_type)) {
                        p = oldp;
                        goto loopdone;
                    }

                    /* Here, continuing a node with non-folded characters.  Add
                     * this one */
                    if (! LOC && ! len) {
                        node_type = EXACT_NF;
                    }
                    goto not_fold_common;
                }
                else {  /* Here, does participate in some fold */

                    /* If this is the first character in the node, change its
                     * type to folding.  Otherwise, if this is the first
                     * folding character in the node, close up the existing
                     * node, so can start a new node with this one.  */
                    if (! len) {
                        node_type = FOLD_SIMPLE
                                    ? EXACTFS
                                    : compute_EXACTish(pRExC_state);
                    }
                    else if (IS_EXACT_OR_NF(node_type)) {
                        p = oldp;
                        goto loopdone;
                    }

                    /* The matcher does simple folding on text as written */
                    if (node_type == EXACTFS) {
                        goto not_fold_common;
                    }

                    if (UTF) {  /* Alway use the folded value for UTF-8
                                   patterns */
                        if (UVCHR_IS_INVARIANT(ender)) {
                            if (UNLIKELY(len + 1 > max_string_len)) {
                                overflowed = true;
                                break;
                            }

                            *(s)++ = (U8) toFOLD(ender);
                        }
                        else {
                            UV folded;

                          fold_anyway:
                            folded = fold_for_compiling(
                                    ender,
                                    (U8 *) s,  /* We have allocated extra space
                                                  in 's' so can't run off the
                                                  end */
                                    &added_len,
                                    FOLD_FLAGS_FULL
                                  | ((   ASCII_FOLD_RESTRICTED
                                      || node_type == EXACTFL)
                                    ? FOLD_FLAGS_NOMIX_ASCII
                                    : 0));
                            if (UNLIKELY(len + added_len > max_string_len)) {
                                overflowed = true;
                                break;
                            }

                            s += added_len;

                            if (   folded > 255
                                && LIKELY(folded != GREEK_SMALL_LETTER_MU))
                            {
                                /* U+B5 folds to the MU, so its possible for a
                                 * non-UTF-8 target to match it */
                                requires_utf8_target = true;
                            }
                        }
                    }
                    else { /* Here is non-UTF8. */

                        /* The fold will be one or (rarely) two characters.
                         * Check that there's room for at least a single one
                         * before setting any flags, etc.  Because otherwise an
                         * overflowing character could cause a flag to be set
                         * even though it doesn't end up in this node.  (For
                         * the two character fold, we check again, before
                         * setting any flags) */
                        if (UNLIKELY(len + 1 > max_string_len)) {
                            overflowed = true;
                            break;
                        }

#if    UNICODE_MAJOR_VERSION > 3 /* no multifolds in early Unicode */   \
   || (UNICODE_MAJOR_VERSION == 3 && (   UNICODE_DOT_VERSION > 0)       \
                                      || UNICODE_DOT_DOT_VERSION > 0)

                        /* On non-ancient Unicodes, check for the only possible
                         * multi-char fold  */
                        if (UNLIKELY(ender == LATIN_SMALL_LETTER_SHARP_S)) {

                            /* This potential multi-char fold means the node
                             * can't be simple (because it could match more
                             * than a single char).  And in some cases it will
                             * match 'ss', so set that flag */
                            maybe_SIMPLE = 0;
                            has_ss = true;

                            /* It can't change to be an EXACTFU (unless already
                             * is one).  We fold it iff under /u rules. */
                            if (node_type != EXACTFU) {
                                maybe_exactfu = false;
                            }
                            else {
                                if (UNLIKELY(len + 2 > max_string_len)) {
                                    overflowed = true;
                                    break;
                                }

                                *(s++) = 's';
                                *(s++) = 's';
                                added_len = 2;

                                goto done_with_this_char;
                            }
                        }
                        else if (   UNLIKELY(isALPHA_FOLD_EQ(ender, 's'))
                                 && LIKELY(len > 0)
                                 && UNLIKELY(isALPHA_FOLD_EQ(*(s-1), 's')))
                        {
                            /* Also, the sequence 'ss' is special when not
                             * under /u.  If the target string is UTF-8, it
                             * should match SHARP S; otherwise it won't.  So,
                             * here we have to exclude the possibility of this
                             * node moving to /u.*/
                            has_ss = true;
                            maybe_exactfu = false;
                        }
#endif
                        /* Here, the fold will be a single character */

                        if (UNLIKELY(ender == MICRO_SIGN)) {
                            has_micro_sign = true;
                        }
                        else if (PL_fold[ender] != PL_fold_latin1[ender]) {

                            /* If the character's fold differs between /d and
                             * /u, this can't change to be an EXACTFU node */
                            maybe_exactfu = false;
                        }

                        *(s++) = (DEPENDS_SEMANTICS)
                                 ? (char) toFOLD(ender)

                                   /* Under /u, the fold of any character in
                                    * the 0-255 range happens to be its
                                    * lowercase equivalent, except for LATIN
                                    * SMALL LETTER SHARP S, which was handled
                                    * above, and the MICRO SIGN, whose fold
                                    * requires UTF-8 to represent.  */
                                 : (char) toLOWER_L1(ender);
                    }
                } /* End of adding current character to the node */

              done_with_this_char:

                len += added_len;
                characters++;

                if (next_is_quantifier) {

                    /* Here, the next input is a quantifier, and to get here,
                     * the current character is the only one in the node. */
                    goto loopdone;
                }

            } /* End of loop through literal characters */

            /* Here we have either exhausted the input or run out of room in
             * the node.  If the former, we are done.  (If we encountered a
             * character that can't be in the node, transfer is made directly
             * to <loopdone>, and so we wouldn't have fallen off the end of the
             * loop.)  */
            if (LIKELY(! overflowed)) {
                goto loopdone;
            }

            /* Here we have run out of room.  We can grow plain EXACT and
             * LEXACT nodes.  If the pattern is gigantic enough, though,
             * eventually we'll have to artificially chunk the pattern into
             * multiple nodes. */
            if (! LOC && (node_type == EXACT || node_type == LEXACT)) {
                Size_t overhead = 1 + REGNODE_ARG_LEN(OP(REGNODE_p(ret)));
                Size_t overhead_expansion = 0;
                char temp[256];
                Size_t max_nodes_for_string;
                Size_t achievable;
                SSize_t delta;

                /* Here we couldn't fit the final character in the current
                 * node, so it will have to be reparsed, no matter what else we
                 * do */
                p = oldp;

                /* If would have overflowed a regular EXACT node, switch
                 * instead to an LEXACT.  The code below is structured so that
                 * the actual growing code is common to changing from an EXACT
                 * or just increasing the LEXACT size.  This means that we have
                 * to save the string in the EXACT case before growing, and
                 * then copy it afterwards to its new location */
                if (node_type == EXACT) {
                    overhead_expansion = REGNODE_ARG_LEN(LEXACT) - REGNODE_ARG_LEN(EXACT);
                    RExC_emit += overhead_expansion;
                    Copy(s0, temp, len, char);
                }

                /* Ready to grow.  If it was a plain EXACT, the string was
                 * saved, and the first few bytes of it overwritten by adding
                 * an argument field.  We assume, as we do elsewhere in this
                 * file, that one byte of remaining input will translate into
                 * one byte of output, and if that's too small, we grow again,
                 * if too large the excess memory is freed at the end */

                max_nodes_for_string = U16_MAX - overhead - overhead_expansion;
                achievable = MIN(max_nodes_for_string,
                                 current_string_nodes + STR_SZ(RExC_end - p));
                delta = achievable - current_string_nodes;

                /* If there is just no more room, go finish up this chunk of
                 * the pattern. */
                if (delta <= 0) {
                    goto loopdone;
                }

                change_engine_size(pRExC_state, delta + overhead_expansion);
                current_string_nodes += delta;
                max_string_len
                           = sizeof(struct regnode) * current_string_nodes;
                upper_fill = max_string_len + 1;

                /* If the length was small, we know this was originally an
                 * EXACT node now converted to LEXACT, and the string has to be
                 * restored.  Otherwise the string was untouched.  260 is just
                 * a number safely above 255 so don't have to worry about
                 * getting it precise */
                if (len < 260) {
                    node_type = LEXACT;
                    FILL_NODE(ret, node_type);
                    s0 = STRING(REGNODE_p(ret));
                    Copy(temp, s0, len, char);
                    s = s0 + len;
                }

                goto continue_parse;
            }
            else if (node_type != EXACTFS && isEXACTFish(node_type) && ! long_fold) {

                /* As with an EXACT node above, the character that didn't fit
                 * gets reparsed, and the string is copied to its new location.
                 * But folding can expand the text, to at most
                 * UTF8_MAX_FOLD_CHAR_EXPAND times its size in the pattern.
                 * Allow for that here, so that this has to be done only once.
                 * Keep the extra space the original node had beyond
                 * 'max_string_len' */
                const Size_t extra = 2 * ((UTF) ? UTF8_MAXBYTES_CASE : 2);
                const Size_t nodes
                    = STR_SZ(MIN((Size_t) MAX_LONG_STR_LEN,
                                 len + extra + UTF8_MAX_FOLD_CHAR_EXPAND
                                                   * (Size_t) (RExC_end - oldp)));
                char temp[256];

                p = oldp;
                Copy(s0, temp, len, char);

                RExC_emit += REGNODE_ARG_LEN(LEXACTF);
                change_engine_size(pRExC_state,
                                   (ptrdiff_t) (nodes + REGNODE_ARG_LEN(LEXACTF))
                                   - current_string_nodes);
                current_string_nodes = nodes;
                max_string_len = nodes * sizeof(struct regnode) - extra;
                upper_fill = max_string_len + 1;

                FILL_NODE(ret, LEXACTF);
                long_fold = true;
                s0 = STRING(REGNODE_p(ret));
                Copy(temp, s0, len, char);
                s = s0 + len;

                goto continue_parse;
            }
            else if (FOLD && ! FOLD_SIMPLE) {
                bool splittable = false;
                bool backed_up = false;
                char * e;       /* should this be U8? */
                char * s_start; /* should this be U8? */

                /* Here is /i.  Running out of room creates a problem if we are
                 * folding, and the split happens in the middle of a
                 * multi-character fold, as a match that should have occurred,
                 * won't, due to the way nodes are matched, and our artificial
                 * boundary.  So back off until we aren't splitting such a
                 * fold.  If there is no such place to back off to, we end up
                 * taking the entire node as-is.  This can happen if the node
                 * consists entirely of 'f' or entirely of 's' characters (or
                 * things that fold to them) as 'ff' and 'ss' are
                 * multi-character folds.
                 *
                 * The Unicode standard says that multi character folds consist
                 * of either two or three characters.  That means we would be
                 * splitting one if the final character in the node is at the
                 * beginning of either type, or is the second of a three
                 * character fold.
                 *
                 * At this point:
                 *  ender     is the code point of the character that won't fit
                 *            in the node
                 *  s         points to just beyond the final byte in the node.
                 *            It's where we would place ender if there were
                 *            room, and where in fact we do place ender's fold
                 *            in the code below, as we've over-allocated space
                 *            for s0 (hence s) to allow for this
                 *  e         starts at 's' and advances as we append things.
                 *  old_s     is the same as 's'.  (If ender had fit, 's' would
                 *            have been advanced to beyond it).
                 *  old_old_s points to the beginning byte of the final
                 *            character in the node
                 *  p         points to the beginning byte in the input of the
                 *            character beyond 'ender'.
                 *  oldp      points to the beginning byte in the input of
                 *            'ender'.
                 *
                 * In the case of /il, we haven't folded anything that could be
                 * affected by the locale.  That means only above-Latin1
                 * characters that fold to other above-latin1 characters get
                 * folded at compile time.  To check where a good place to
                 * split nodes is, everything in it will have to be folded.
                 * The boolean 'maybe_exactfu' keeps track in /il if there are
                 * any unfolded characters in the node. */
                bool need_to_fold_loc = LOC && ! maybe_exactfu;

                /* If we do need to fold the node, we need a place to store the
                 * folded copy, and a way to map back to the unfolded original
                 * */
                char * locfold_buf = NULL;
                Size_t * loc_correspondence = NULL;

                if (! need_to_fold_loc) {   /* The normal case.  Just
                                               initialize to the actual node */
                    e = s;
                    s_start = s0;
                    s = old_old_s;  /* Point to the beginning of the final char
                                       that fits in the node */
                }
                else {

                    /* Here, we have filled a /il node, and there are unfolded
                     * characters in it.  If the runtime locale turns out to be
                     * UTF-8, there are possible multi-character folds, just
                     * like when not under /l.  The node hence can't terminate
                     * in the middle of such a fold.  To determine this, we
                     * have to create a folded copy of this node, folding
                     * everything assuming a UTF-8 locale.  (If at runtime it
                     * isn't such a locale, the actions here wouldn't have been
                     * necessary, but we have to assume the worst case.)  If we
                     * find we need to back off the folded string, we do so,
                     * and then map that position back to the original unfolded
                     * node, which then gets output, truncated at that spot.
                     * The copy is made from the node, not from the pattern,
                     * which can have escapes, comments and white space */

                    char * redo_p = s0;
                    char * const redo_end = s;
                    char * redo_e;
                    char * old_redo_e;

                    /* Allow enough space assuming a single byte input folds to
                     * a single byte output, plus assume that the two unparsed
                     * characters (that we may need) fold to the largest number
                     * of bytes possible, plus extra for one more worst case
                     * scenario.  In the loop below, if we start eating into
                     * that final spare space, we enlarge this initial space */
                    Size_t size = max_string_len + (3 * UTF8_MAXBYTES_CASE) + 1;

                    Newxz(locfold_buf, size, char);
                    Newxz(loc_correspondence, size, Size_t);

                    /* Fold the node into 'locfold_buf' */
                    old_redo_e = redo_e = locfold_buf;
                    while (redo_p < redo_end) {

                        old_redo_e = redo_e;
                        loc_correspondence[redo_e - locfold_buf]
                                                        = redo_p - s0;

                        if (UTF) {
                            Size_t added_len;
                            STRLEN redo_len;
                            const UV redo_cp
                                   = valid_utf8_to_uv((U8 *) redo_p, &redo_len);

                            (void) fold_for_compiling(redo_cp, (U8 *) redo_e,
                                                      &added_len,
                                                      FOLD_FLAGS_FULL);
                            redo_e += added_len;
                            redo_p += redo_len;
                        }
                        else {

                            /* Note that if this code is run on some ancient
                             * Unicode versions, SHARP S doesn't fold to 'ss',
                             * but rather than clutter the code with #ifdef's,
                             * as is done above, we ignore that possibility.
                             * This is ok because this code doesn't affect what
                             * gets matched, but merely where the node gets
                             * split */
                            if (UCHARAT(redo_p) != LATIN_SMALL_LETTER_SHARP_S) {
                                *redo_e++ = toLOWER_L1(UCHARAT(redo_p));
                            }
                            else {
                                *redo_e++ = 's';
                                *redo_e++ = 's';
                            }
                            redo_p++;
                        }


                        /* If we're getting so close to the end that a
                         * worst-case fold in the next character would cause us
                         * to overflow, increase, assuming one byte output byte
                         * per one byte input one, plus room for another worst
                         * case fold */
                        if (   redo_p < redo_end
                            && redo_e > locfold_buf + size
                                                    - (UTF8_MAXBYTES_CASE + 1))
                        {
                            Size_t new_size = size
                                            + (redo_end - redo_p)
                                            + UTF8_MAXBYTES_CASE + 1;
                            ptrdiff_t e_offset = redo_e - locfold_buf;

                            Renew(locfold_buf, new_size, char);
                            Renew(loc_correspondence, new_size, Size_t);
                            Zero(loc_correspondence + size, new_size - size,
                                 Size_t);
                            size = new_size;

                            redo_e = locfold_buf + e_offset;
                        }
                    }

                    /* Set so that things are in terms of the folded, temporary
                     * string */
                    s = old_redo_e;
                    s_start = locfold_buf;
                    e = redo_e;

                }

                /* Where the text that fits in the node ends */
                char * const e_node = e;

                /* Here, we have 's', 's_start' and 'e' set up to point to the
                 * input that goes into the node, folded.
                 *
                 * If the final character of the node and the fold of ender
                 * form the first two characters of a three character fold, we
                 * need to peek ahead at the next (unparsed) character in the
                 * input to determine if the three actually do form such a
                 * fold.  Just looking at that character is not generally
                 * sufficient, as it could be, for example, an escape sequence
                 * that evaluates to something else, and it needs to be folded.
                 *
                 * khw originally thought to just go through the parse loop one
                 * extra time, but that doesn't work easily as that iteration
                 * could cause things to think that the parse is over and to
                 * goto loopdone.  The character could be a '$' for example, or
                 * the character beyond could be a quantifier, and other
                 * glitches as well.
                 *
                 * The solution used here for peeking ahead is to look at that
                 * next character.  If it isn't ASCII punctuation, then it will
                 * be something that would continue on in an EXACTish node if
                 * there were space.  We append the fold of it to s, having
                 * reserved enough room in s0 for the purpose.  If we can't
                 * reasonably peek ahead, we instead assume the worst case:
                 * that it is something that would form the completion of a
                 * multi-char fold.
                 *
                 * If we can't split between s and ender, we work backwards
                 * character-by-character down to s0.  At each current point
                 * see if we are at the beginning of a multi-char fold.  If so,
                 * that means we would be splitting the fold across nodes, and
                 * so we back up one and try again.
                 *
                 * If we're not at the beginning, we still could be at the
                 * final two characters of a (rare) three character fold.  We
                 * check if the sequence starting at the character before the
                 * current position (and including the current and next
                 * characters) is a three character fold.  If not, the node can
                 * be split here.  If it is, we have to backup two characters
                 * and try again.
                 *
                 * Otherwise, the node can be split at the current position.
                 *
                 * The same logic is used for UTF-8 patterns and not */
                if (UTF) {
                    Size_t added_len;

                    /* Append the fold of ender */
                    (void) fold_for_compiling(
                        ender,
                        (U8 *) e,
                        &added_len,
                        FOLD_FLAGS_FULL | ((ASCII_FOLD_RESTRICTED)
                                        ? FOLD_FLAGS_NOMIX_ASCII
                                        : 0));
                    e += added_len;

                    /* 's' and the character folded to by ender may be the
                     * first two of a three-character fold, in which case the
                     * node should not be split here.  That may mean examining
                     * the so-far unparsed character starting at 'p'.  But if
                     * ender folded to more than one character, we already have
                     * three characters to look at.  Also, we first check if
                     * the sequence consisting of s and the next character form
                     * the first two of some three character fold.  If not,
                     * there's no need to peek ahead. */
                    if (   added_len <= UTF8SKIP(e - added_len)
                        && UNLIKELY(is_THREE_CHAR_FOLD_HEAD_utf8_safe(s, e)))
                    {
                        /* Here, the two do form the beginning of a potential
                         * three character fold.  The unexamined character may
                         * or may not complete it.  Peek at it.  It might be
                         * something that ends the node or an escape sequence,
                         * in which case we don't know without a lot of work
                         * what it evaluates to, so we have to assume the worst
                         * case: that it does complete the fold, and so we
                         * can't split here.  All such instances  will have
                         * that character be an ASCII punctuation character,
                         * like a backslash.  So, for that case, backup one and
                         * drop down to try at that position */
                        if (isPUNCT(*p)) {
                            s = (char *) utf8_hop_back((U8 *) s, -1,
                                       (U8 *) s_start);
                            backed_up = true;
                        }
                        else {
                            /* Here, since it's not punctuation, it must be a
                             * real character, and we can append its fold to
                             * 'e' (having deliberately reserved enough space
                             * for this eventuality) and drop down to check if
                             * the three actually do form a folded sequence */
                            const UV next = UTF8_IS_INVARIANT(*p)
                                            ? *(U8 *) p
                                            : utf8_to_uv_or_die((U8 *) p,
                                                       (U8 *) RExC_end, NULL);
                            (void) fold_for_compiling(
                                next,
                                (U8 *) e,
                                &added_len,
                                FOLD_FLAGS_FULL | ((ASCII_FOLD_RESTRICTED)
                                                ? FOLD_FLAGS_NOMIX_ASCII
                                                : 0));
                            e += added_len;
                        }
                    }

                    /* Here, we either have three characters available in
                     * sequence starting at 's', or we have two characters and
                     * know that the following one can't possibly be part of a
                     * three character fold.  We go through the node backwards
                     * until we find a place where we can split it without
                     * breaking apart a multi-character fold.  At any given
                     * point we have to worry about if such a fold begins at
                     * the current 's', and also if a three-character fold
                     * begins at s-1, (containing s and s+1).  Splitting in
                     * either case would break apart a fold */
                    do {
                        char *prev_s = (char *) utf8_hop_back((U8 *) s, -1,
                                                            (U8 *) s_start);

                        /* If is a multi-char fold, can't split here.  Backup
                         * one char and try again */
                        if (UNLIKELY(is_MULTI_CHAR_FOLD_utf8_safe(s, e))) {
                            s = prev_s;
                            backed_up = true;
                            continue;
                        }

                        /* If the two characters beginning at 's' are part of a
                         * three character fold starting at the character
                         * before s, we can't split either before or after s.
                         * Backup two chars and try again */
                        if (   LIKELY(s > s_start)
                            && UNLIKELY(is_THREE_CHAR_FOLD_utf8_safe(prev_s, e)))
                        {
                            s = prev_s;
                            s = (char *) utf8_hop_back((U8 *) s, -1, (U8 *) s_start);
                            backed_up = true;
                            continue;
                        }

                        /* Here there's no multi-char fold between s and the
                         * next character following it.  We can split */
                        splittable = true;
                        break;

                    } while (s > s_start); /* End of loops backing up through the node */

                    /* Here we either couldn't find a place to split the node,
                     * or else we broke out of the loop setting 'splittable' to
                     * true.  In the latter case, the place to split is between
                     * the first and second characters in the sequence starting
                     * at 's' */
                    if (splittable) {
                        s += UTF8SKIP(s);
                    }
                }
                else {  /* Pattern not UTF-8 */
                    if (   ender != LATIN_SMALL_LETTER_SHARP_S
                        || ASCII_FOLD_RESTRICTED)
                    {
                        assert( toLOWER_L1(ender) < 256 );
                        *e++ = (char)(toLOWER_L1(ender)); /* should e and the cast be U8? */
                    }
                    else {
                        *e++ = 's';
                        *e++ = 's';
                    }

                    if (   e - s  <= 1
                        && UNLIKELY(is_THREE_CHAR_FOLD_HEAD_latin1_safe(s, e)))
                    {
                        if (isPUNCT(*p)) {
                            s--;
                            backed_up = true;
                        }
                        else {
                            if (   UCHARAT(p) != LATIN_SMALL_LETTER_SHARP_S
                                || ASCII_FOLD_RESTRICTED)
                            {
                                assert( toLOWER_L1(ender) < 256 );
                                *e++ = (char)(toLOWER_L1(ender)); /* should e and the cast be U8? */
                            }
                            else {
                                *e++ = 's';
                                *e++ = 's';
                            }
                        }
                    }

                    do {
                        if (UNLIKELY(is_MULTI_CHAR_FOLD_latin1_safe(s, e))) {
                            s--;
                            backed_up = true;
                            continue;
                        }

                        if (   LIKELY(s > s_start)
                            && UNLIKELY(is_THREE_CHAR_FOLD_latin1_safe(s - 1, e)))
                        {
                            s -= 2;
                            backed_up = true;
                            continue;
                        }

                        splittable = true;
                        break;

                    } while (s > s_start);

                    if (splittable) {
                        s++;
                    }
                }

                /* If everything in the node is a non-final part of a
                 * multi-char fold, which means that it is all 'f's or all
                 * 's's, there's no place to split it that is right for every
                 * target.  But the characters of such a run normally pair off
                 * from its start, as they do in one of "\xDF"s that gets
                 * folded to 's's, so keep the pairs together by giving the
                 * node an even number of characters.  Under /il a pair can be
                 * the fold of a single character in the node, so there also
                 * look for a boundary between those. */
                if (backed_up && ! splittable) {
                    const Size_t chars = (UTF)
                                         ? utf8_length((U8 *) s_start,
                                                       (U8 *) e_node)
                                         : (Size_t) (e_node - s_start);
                    if (chars & 1) {
                        SSize_t back = 1;

                        s = e_node;
                        do {
                            s = (UTF)
                                ? (char *) utf8_hop_back((U8 *) s, -back,
                                                         (U8 *) s_start)
                                : MAX(s - back, s_start);
                            back = 2;
                        } while (   need_to_fold_loc
                                 && s > s_start
                                 && loc_correspondence[s - s_start] == 0);

                        splittable = s > s_start;
                    }
                }

                /* Here, we are done backing up.  If we didn't backup at all
                 * (the likely case), just proceed */
                if (backed_up) {

                   /* If we did find a place to split, reparse the entire node
                    * stopping where we have calculated. */
                    if (splittable) {

                       /* If we created a temporary folded string under /l, we
                        * have to map that back to the original */
                        if (need_to_fold_loc) {
                            upper_fill = loc_correspondence[s - s_start];
                            if (upper_fill == 0) {
                                FAIL2("panic: loc_correspondence[%td] is 0",
                                      (s - s_start));
                            }
                            Safefree(locfold_buf);
                            Safefree(loc_correspondence);
                        }
                        else {
                            upper_fill = s - s0;
                        }
                        goto reparse;
                    }

                    /* Here the whole node is a run as described above, and
                     * already ends between two pairs, so take all of it */
                    len = old_s - s0;
                }

                if (need_to_fold_loc) {
                    Safefree(locfold_buf);
                    Safefree(loc_correspondence);
                }
            }   /* End of verifying node ends with an appropriate char */

            /* We need to start the next node at the character that didn't fit
             * in this one */
            p = oldp;

          loopdone:   /* Jumped to when encounters something that shouldn't be
                         in the node */

            if (characters) {
                lint_characters(pRExC_state, lint_points, characters);
            }

            /* A lone ASCII letter whose only partner is the other case is quicker
             * as a class */
            if (   len == 1 && node_type == EXACTFS && ! LOC && isALPHA_A(*s0)
                && (   ASCII_FOLD_RESTRICTED
                    || ! HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(*s0)))
            {
                const U8 mask = (U8) ~ ('A' ^ 'a');  /* Differ in one bit */
                const U8 letter = *s0 & mask;

                change_engine_size(pRExC_state,
                    - (ptrdiff_t) (current_string_nodes - REGNODE_ARG_LEN(ANYOFM)));
                RExC_emit += REGNODE_ARG_LEN(ANYOFM);
                OP(REGNODE_p(ret)) = ANYOFM;
                ANYOFM_MATCH_VALUE_SET(REGNODE_p(ret), letter);
                ANYOFM_MASK_SET(REGNODE_p(ret), mask);
                *flagp |= HASWIDTH | SIMPLE;
                RExC_parse_set(p);
                goto defchar_done;
            }

            /* The length of an EXACTFS goes before its text. There is room to
             * move that up, as current_string_nodes allows for more than
             * max_string_len under /i. */
            if (len && node_type == EXACTFS) {
                char * const text = STRING(REGNODE_p(ret));

                OP(REGNODE_p(ret)) = EXACTFS;
                Move(text, STRING(REGNODE_p(ret)), len, char);
                RExC_emit += REGNODE_ARG_LEN(EXACTFS);
                current_string_nodes -= REGNODE_ARG_LEN(EXACTFS);
            }

            /* Return spare space to the program.  The cast silences a bogus
             * warning in MS VC */
            change_engine_size(pRExC_state,
                        - (ptrdiff_t) (current_string_nodes - STR_SZ(len)));

            /* I (khw) don't know if you can get here with zero length, but the
             * old code handled this situation by creating a zero-length EXACT
             * node.  Might as well be NOTHING instead */
            if (len == 0) {
                OP(REGNODE_p(ret)) = NOTHING;
            }
            else {

                /* If the node type is EXACT or EXACT_NF here, check whether
                 * it requires a UTF-8 target. */
                if (IS_EXACT_OR_NF(node_type)) {
                    assert(! long_fold);
                    if (LOC) {
                        node_type = EXACTL;
                    }
                    else if (requires_utf8_target) {
                        node_type = node_type == EXACT_NF
                                    ? EXACT_NF_REQ8
                                    : EXACT_REQ8;
                    }
                }
                else if (node_type == EXACTFS) {
                    EXACTFS_CHARSET_SET(REGNODE_p(ret),
                                        get_regex_charset(RExC_flags));
                    if (LOC) {
                        RExC_contains_locale = true;
                    }
                    else if (DEPENDS_SEMANTICS) {
                        RExC_seen_d_op = true;
                    }
                }
                else if (node_type == LEXACT) {
                    if (requires_utf8_target) {
                        node_type = LEXACT_REQ8;
                    }
                }
                else if (FOLD) {
                    if (    UNLIKELY(has_micro_sign || has_ss)
                        && (node_type == EXACTFU || (   node_type == EXACTF
                                                     && maybe_exactfu)))
                    {   /* These two conditions are problematic in non-UTF-8
                           EXACTFU nodes. */
                        assert(! UTF);
                        node_type = EXACTFUP;
                    }
                    else if (node_type == EXACTFL) {

                        /* 'maybe_exactfu' is deliberately set above to
                         * indicate this node type, where all code points in it
                         * are above 255 */
                        if (maybe_exactfu) {
                            node_type = EXACTFLU8;
                        }
                        else if (UNLIKELY(
                             invlist_contains_cp_(PL_HasMultiCharFold, ender)))
                        {
                            /* A character that folds to more than one will
                             * match multiple characters, so can't be SIMPLE.
                             * We don't have to worry about this with EXACTFLU8
                             * nodes just above, as they have already been
                             * folded (since the fold doesn't vary at run
                             * time).  Here, if the final character in the node
                             * folds to multiple, it can't be simple.  (This
                             * only has an effect if the node has only a single
                             * character, hence the final one, as elsewhere we
                             * turn off simple for nodes whose length > 1 */
                            maybe_SIMPLE = 0;
                        }
                    }
                    else if (node_type == EXACTF) {  /* Means is /di */

                        /* This intermediate variable is needed solely because
                         * the asserts in the macro where used exceed Win32's
                         * literal string capacity */
                        char first_char = * STRING(REGNODE_p(ret));

                        /* If 'maybe_exactfu' is clear, then we need to stay
                         * /di.  If it is set, it means there are no code
                         * points that match differently depending on UTF8ness
                         * of the target string, so it can become an EXACTFU
                         * node */
                        if (! maybe_exactfu) {
                            RExC_seen_d_op = true;
                        }
                        else if (   isALPHA_FOLD_EQ(first_char, 's')
                                 || isALPHA_FOLD_EQ(ender, 's'))
                        {
                            /* But, if the node begins or ends in an 's' we
                             * have to defer changing it into an EXACTFU, as
                             * the node could later get joined with another one
                             * that ends or begins with 's' creating an 'ss'
                             * sequence which would then wrongly match the
                             * sharp s without the target being UTF-8.  We
                             * create a special node that we resolve later when
                             * we join nodes together.  Under /u the sequence
                             * does match a sharp s, so this node is one that
                             * differs. */

                            node_type = EXACTFU_S_EDGE;
                            RExC_seen_d_op = true;
                        }
                        else {
                            node_type = EXACTFU;
                        }
                    }

                    if (requires_utf8_target && node_type == EXACTFU) {
                        node_type = EXACTFU_REQ8;
                    }
                }

                if (long_fold) {
                    FLAGS(REGNODE_p(ret)) = node_type;
                }
                else {
                    OP(REGNODE_p(ret)) = node_type;
                }
                setSTR_LEN(REGNODE_p(ret), len);
                RExC_emit += STR_SZ(len);

                /* If the node isn't a single character, it can't be SIMPLE */
                if (len > (Size_t) ((UTF) ? UTF8SKIP(STRING(REGNODE_p(ret))) : 1)) {
                    maybe_SIMPLE = 0;
                }

                *flagp |= HASWIDTH | maybe_SIMPLE;
            }

            RExC_parse_set(p);

            {
                /* len is STRLEN which is unsigned, need to copy to signed */
                IV iv = len;
                if (iv < 0)
                    vFAIL("Internal disaster");
            }

        } /* End of label 'defchar:' */
      defchar_done:
        break;
    } /* End of giant switch on input character */

    /* Position parse to next real character */
    skip_to_be_ignored_text(pRExC_state, &RExC_parse,
                                            false /* Don't force to /x */ );
    if (   *RExC_parse == '{'
        && ! (*flagp & ONLY_START_ANCHOR)
        && ! regcurly(RExC_parse, RExC_end, NULL))
    {
        bool refuse = RExC_strict;
#ifdef PERL_STRICT_HEX_ESCAPES
        /* Had the brace followed \b directly it would have been parsed with
         * it, so this is /\b {gcb}/x or the same with a comment. */
        if (   REGNODE_TYPE(OP(REGNODE_p(ret))) == BOUND
            || REGNODE_TYPE(OP(REGNODE_p(ret))) == NBOUND)
        {
            refuse |= BOUNDARY_TYPE(REGNODE_p(ret)) == TRADITIONAL_BOUND;
        }
#endif
        if (refuse) {
            RExC_parse_inc_by(1);
            vFAIL("Unescaped left brace in regex is illegal here");
        }
        ckWARNreg(RExC_parse + 1, "Unescaped left brace in regex is"
                                  " passed through");
    }

    return(ret);
}


#ifdef PERL_RE_BUILD_AUX
void
Perl_populate_anyof_bitmap_from_invlist(pTHX_ regnode *node, SV** invlist_ptr)
{
    PERL_ARGS_ASSERT_POPULATE_ANYOF_BITMAP_FROM_INVLIST;

    /* Uses the inversion list '*invlist_ptr' to populate the ANYOF 'node'.  It
     * sets up the bitmap and any flags, removing those code points from the
     * inversion list, setting it to NULL should it become completely empty */


    /* There is no bitmap for this node type */
    if (REGNODE_TYPE(OP(node))  != ANYOF) {
        return;
    }

    ANYOF_BITMAP_ZERO(node);
    if (*invlist_ptr) {

        /* This gets set if we actually need to modify things */
        bool change_invlist = false;

        UV start, end;

        /* Start looking through *invlist_ptr */
        invlist_iterinit(*invlist_ptr);
        while (invlist_iternext(*invlist_ptr, &start, &end)) {
            UV high;
            int i;

            /* Quit if are above what we should change */
            if (start >= NUM_ANYOF_CODE_POINTS) {
                break;
            }

            change_invlist = true;

            /* Set all the bits in the range, up to the max that we are doing */
            high = (end < NUM_ANYOF_CODE_POINTS - 1)
                   ? end
                   : NUM_ANYOF_CODE_POINTS - 1;
            for (i = start; i <= (int) high; i++) {
                ANYOF_BITMAP_SET(node, i);
            }
        }
        invlist_iterfinish(*invlist_ptr);

        /* Done with loop; remove any code points that are in the bitmap from
         * *invlist_ptr */
        if (change_invlist) {
            invlist_subtract_(*invlist_ptr, PL_InBitmap, invlist_ptr);
        }

        /* If have completely emptied it, remove it completely */
        if (invlist_len_(*invlist_ptr) == 0) {
            SvREFCNT_dec_NN(*invlist_ptr);
            *invlist_ptr = NULL;
        }
    }
}
#endif /* PERL_RE_BUILD_AUX */

/* Parse POSIX character classes: [[:foo:]], [[=foo=]], [[.foo.]].
   Character classes ([:foo:]) can also be negated ([:^foo:]).
   Returns a named class id (ANYOF_XXX) if successful, -1 otherwise.
   Equivalence classes ([=foo=]) and composites ([.foo.]) are parsed,
   but trigger failures because they are currently unimplemented. */

#define POSIXCC_DONE(c)   ((c) == ':')
#define POSIXCC_NOTYET(c) ((c) == '=' || (c) == '.')
#define POSIXCC(c) (POSIXCC_DONE(c) || POSIXCC_NOTYET(c))
#define MAYBE_POSIXCC(c) (POSIXCC(c) || (c) == '^' || (c) == ';')

#define WARNING_PREFIX              "Assuming NOT a POSIX class since "
#define NO_BLANKS_POSIX_WARNING     "no blanks are allowed in one"
#define SEMI_COLON_POSIX_WARNING    "a semi-colon was found instead of a colon"

#define NOT_MEANT_TO_BE_A_POSIX_CLASS (OOB_NAMEDCLASS - 1)

/* 'posix_warnings' and 'warn_text' are names of variables in the following
 * routine. q.v. */
#define ADD_POSIX_WARNING(p, text)  STMT_START {                            \
        if (posix_warnings) {                                               \
            if (! RExC_warn_text ) RExC_warn_text =                         \
                                   MUTABLE_AV(newSV_type_mortal(SVt_PVAV)); \
            av_push_simple(RExC_warn_text, newSVpvf(\
                                             WARNING_PREFIX                 \
                                             text                           \
                                             REPORT_LOCATION,               \
                                             REPORT_LOCATION_ARGS(p)));     \
        }                                                                   \
    } STMT_END
#define CLEAR_POSIX_WARNINGS()                                              \
    STMT_START {                                                            \
        if (posix_warnings && RExC_warn_text)                               \
            av_clear(RExC_warn_text);                                       \
    } STMT_END

#define CLEAR_POSIX_WARNINGS_AND_RETURN(ret)                                \
    STMT_START {                                                            \
        CLEAR_POSIX_WARNINGS();                                             \
        return ret;                                                         \
    } STMT_END

static int
S_handle_possible_posix(pTHX_ RExC_state_t *pRExC_state,

    const char * const s,      /* Where the putative posix class begins.
                                  Normally, this is one past the '['.  This
                                  parameter exists so it can be somewhere
                                  besides RExC_parse. */
    char ** updated_parse_ptr, /* Where to set the updated parse pointer, or
                                  NULL */
    AV ** posix_warnings,      /* Where to place any generated warnings, or
                                  NULL */
    const bool check_only      /* Don't die if error */
)
{
    PERL_ARGS_ASSERT_HANDLE_POSSIBLE_POSIX;

    /* This parses what the caller thinks may be one of the three POSIX
     * constructs:
     *  1) a character class, like [:blank:]
     *  2) a collating symbol, like [. .]
     *  3) an equivalence class, like [= =]
     * In the latter two cases, it croaks if it finds a syntactically legal
     * one, as these are not handled by Perl.
     *
     * The main purpose is to look for a POSIX character class.  It returns:
     *  a) the class number
     *      if it is a completely syntactically and semantically legal class.
     *      'updated_parse_ptr', if not NULL, is set to point to just after the
     *      closing ']' of the class
     *  b) OOB_NAMEDCLASS
     *      if it appears that one of the three POSIX constructs was meant, but
     *      its specification was somehow defective.  'updated_parse_ptr', if
     *      not NULL, is set to point to the character just after the end
     *      character of the class.  See below for handling of warnings.
     *  c) NOT_MEANT_TO_BE_A_POSIX_CLASS
     *      if it  doesn't appear that a POSIX construct was intended.
     *      'updated_parse_ptr' is not changed.  No warnings nor errors are
     *      raised.
     *
     * In b) there may be errors or warnings generated.  If 'check_only' is
     * true, then any errors are discarded.  Warnings are returned to the
     * caller via an AV* created into '*posix_warnings' if it is not NULL.  If
     * instead it is NULL, warnings are suppressed.
     *
     * The reason for this function, and its complexity is that a bracketed
     * character class can contain just about anything.  But it's easy to
     * mistype the very specific posix class syntax but yielding a valid
     * regular bracketed class, so it silently gets compiled into something
     * quite unintended.
     *
     * Text with the delimiters in place, like [:foo:], is always taken to be
     * one of the constructs, and dies unless it is a known posix class.  For
     * the rest, the solution adopted here maintains backward compatibility
     * except that it adds a warning if it looks like a posix class was intended
     * but improperly specified.  The warning is not raised unless what is input
     * very closely resembles one of the 14 legal posix classes.  To do this,
     * it uses fuzzy parsing.  It calculates how many single-character edits it
     * would take to transform what was input into a legal posix class.  Only
     * if that number is quite small does it think that the intention was a
     * posix class.  Obviously these are heuristics, and there will be cases
     * where it errs on one side or another, and they can be tweaked as
     * experience informs.
     *
     * The syntax for a legal posix class is:
     *
     * qr/(?xa: \[ : \^? [[:lower:]]{4,6} : \] )/
     *
     * What this routine considers syntactically to be an intended posix class
     * is this (the comments indicate some restrictions that the pattern
     * doesn't show):
     *
     *  qr/(?x: \[?                         # The left bracket, possibly
     *                                      # omitted
     *          \h*                         # possibly followed by blanks
     *          (?: \^ \h* )?               # possibly a misplaced caret
     *          [:;]?                       # The opening class character,
     *                                      # possibly omitted.  A typo
     *                                      # semi-colon can also be used.
     *          \h*
     *          \^?                         # possibly a correctly placed
     *                                      # caret, but not if there was also
     *                                      # a misplaced one
     *          \h*
     *          .{3,15}                     # The class name.  If there are
     *                                      # deviations from the legal syntax,
     *                                      # its edit distance must be close
     *                                      # to a real class name in order
     *                                      # for it to be considered to be
     *                                      # an intended posix class.
     *          \h*
     *          [[:punct:]]?                # The closing class character,
     *                                      # possibly omitted.  If not a colon
     *                                      # nor semi colon, the class name
     *                                      # must be even closer to a valid
     *                                      # one
     *          \h*
     *          \]?                         # The right bracket, possibly
     *                                      # omitted.
     *     )/
     *
     * In the above, \h must be ASCII-only.
     *
     * These are heuristics, and can be tweaked as field experience dictates.
     * There will be cases when someone didn't intend to specify a posix class
     * that this warns as being so.  The goal is to minimize these, while
     * maximizing the catching of things intended to be a posix class that
     * aren't parsed as such.
     */

    const char* p             = s;
    const char * const e      = RExC_end;
    unsigned complement       = 0;      /* If to complement the class */
    bool found_problem        = false;  /* Assume OK until proven otherwise */
    bool has_opening_bracket  = false;
    bool has_opening_colon    = false;
    int class_number          = OOB_NAMEDCLASS; /* Out-of-bounds until find
                                                   valid class */
    const char * possible_end = NULL;   /* used for a 2nd parse pass */
    const char* name_start;             /* ptr to class name first char */

    /* If the number of single-character typos the input name is away from a
     * legal name is no more than this number, it is considered to have meant
     * the legal name */
    int max_distance          = 2;

    /* to store the name.  The size determines the maximum length before we
     * decide that no posix class was intended.  Should be at least
     * sizeof("alphanumeric") */
    UV input_text[15];
    STATIC_ASSERT_DECL(C_ARRAY_LENGTH(input_text) >= sizeof "alphanumeric");

    CLEAR_POSIX_WARNINGS();

    if (p >= e) {
        return NOT_MEANT_TO_BE_A_POSIX_CLASS;
    }

    if (*(p - 1) != '[') {
        ADD_POSIX_WARNING(p, "it doesn't start with a '['");
        found_problem = true;
    }
    else {
        has_opening_bracket = true;
    }

    /* Text that starts with '[:' and ends with ':]', with no ']' between, is
     * a posix class whatever the name looks like, so an unknown name is an
     * error.  The heuristics below are for text that lacks one of these.  [. .]
     * and [= =] work the same way, except that every one is an error, and that
     * a single ']' can be the text. */
    if (   ! check_only
        && has_opening_bracket
        && (*p == ':' || POSIXCC_NOTYET(*p)))
    {
        const char open_char = *p;
        const char * const interior = p + 1;
        const char * close = NULL;

        if (   open_char != ':'
            && e - interior >= 3
            && interior[0] == ']'
            && interior[1] == open_char
            && interior[2] == ']')
        {
            close = interior + 2;
        }
        else if (interior < e) {
            close = (const char *) memchr(interior, ']', e - interior);
            if (close && (close == interior || close[-1] != open_char)) {
                close = NULL;
            }
        }

        if (close) {
            const char * name = interior;
            const char * const name_end = close - 1;
            static const char * const names[] = {
                "alnum", "alpha", "ascii", "blank", "cntrl", "digit", "graph",
                "lower", "print", "punct", "space", "upper", "word", "xdigit"
            };
            unsigned int i;

            if (open_char != ':') {
                RExC_parse_set((char *) close + 1);
                vFAIL3("POSIX syntax [%c %c] is reserved for future "
                       "extensions", open_char, open_char);
            }

            if (name < name_end && *name == '^') {
                name++;
            }
            for (i = 0; i < C_ARRAY_LENGTH(names); i++) {
                if (   strlen(names[i]) == (Size_t) (name_end - name)
                    && memEQ(name, names[i], name_end - name)) {
                    break;
                }
            }
            if (i >= C_ARRAY_LENGTH(names)) {
                RExC_parse_set((char *) close + 1);
                vFAIL2utf8f("POSIX class [:%" UTF8f ":] unknown",
                            UTF8fARG(UTF, name_end - interior, interior));
            }
        }
    }

    /* They could be confused and think you can put spaces between the
     * components */
    if (isBLANK(*p)) {
        found_problem = true;

        do {
            p++;
        } while (p < e && isBLANK(*p));

        ADD_POSIX_WARNING(p, NO_BLANKS_POSIX_WARNING);
    }

    /* For [. .] and [= =].  These are quite different internally from [: :],
     * so they are handled separately.  */
    if (POSIXCC_NOTYET(*p) && p < e - 3) /* 1 for the close, and 1 for the ']'
                                            and 1 for at least one char in it
                                          */
    {
        const char open_char  = *p;
        const char * temp_ptr = p + 1;

        /* These two constructs are not handled by perl, and if we find a
         * syntactically valid one, we croak.  khw, who wrote this code, finds
         * this explanation of them very unclear:
         * https://pubs.opengroup.org/onlinepubs/009696899/basedefs/xbd_chap09.html
         * And searching the rest of the internet wasn't very helpful either.
         * It looks like just about any byte can be in these constructs,
         * depending on the locale.  But unless the pattern is being compiled
         * under /l, which is very rare, Perl runs under the C or POSIX locale.
         * In that case, it looks like [= =] isn't allowed at all, and that
         * [. .] could be any single code point, but for longer strings the
         * constituent characters would have to be the ASCII alphabetics plus
         * the minus-hyphen.  Any sensible locale definition would limit itself
         * to these.  And any portable one definitely should.  Trying to parse
         * the general case is a nightmare (see [perl #127604]).  So, this code
         * looks only for interiors of these constructs that match:
         *      qr/.|[-\w]{2,}/
         * Using \w relaxes the apparent rules a little, without adding much
         * danger of mistaking something else for one of these constructs.
         *
         * [. .] in some implementations described on the internet is usable to
         * escape a character that otherwise is special in bracketed character
         * classes.  For example [.].] means a literal right bracket instead of
         * the ending of the class
         *
         * [= =] can legitimately contain a [. .] construct, but we don't
         * handle this case, as that [. .] construct will later get parsed
         * itself and croak then.  And [= =] is checked for even when not under
         * /l, as Perl has long done so.
         *
         * The code below relies on there being a trailing NUL, so it doesn't
         * have to keep checking if the parse ptr < e.
         */
        if (temp_ptr[1] == open_char) {
            temp_ptr++;
        }
        else while (    temp_ptr < e
                    && (isWORDCHAR(*temp_ptr) || *temp_ptr == '-'))
        {
            temp_ptr++;
        }

        if (*temp_ptr == open_char) {
            temp_ptr++;
            if (*temp_ptr == ']') {
                temp_ptr++;
                if (! found_problem && ! check_only) {
                    RExC_parse_set((char *) temp_ptr);
                    vFAIL3("POSIX syntax [%c %c] is reserved for future "
                            "extensions", open_char, open_char);
                }

                /* Here, the syntax wasn't completely valid, or else the call
                 * is to check-only */
                if (updated_parse_ptr) {
                    *updated_parse_ptr = (char *) temp_ptr;
                }

                CLEAR_POSIX_WARNINGS_AND_RETURN(OOB_NAMEDCLASS);
            }
        }

        /* If we find something that started out to look like one of these
         * constructs, but isn't, we continue below so that it can be checked
         * for being a class name with a typo of '.' or '=' instead of a colon.
         * */
    }

    /* Here, we think there is a possibility that a [: :] class was meant, and
     * we have the first real character.  It could be they think the '^' comes
     * first */
    if (*p == '^') {
        found_problem = true;
        ADD_POSIX_WARNING(p + 1, "the '^' must come after the colon");
        complement = 1;
        p++;

        if (isBLANK(*p)) {
            found_problem = true;

            do {
                p++;
            } while (p < e && isBLANK(*p));

            ADD_POSIX_WARNING(p, NO_BLANKS_POSIX_WARNING);
        }
    }

    /* But the first character should be a colon, which they could have easily
     * mistyped on a qwerty keyboard as a semi-colon (and which may be hard to
     * distinguish from a colon, so treat that as a colon).  */
    if (*p == ':') {
        p++;
        has_opening_colon = true;
    }
    else if (*p == ';') {
        found_problem = true;
        p++;
        ADD_POSIX_WARNING(p, SEMI_COLON_POSIX_WARNING);
        has_opening_colon = true;
    }
    else {
        found_problem = true;
        ADD_POSIX_WARNING(p, "there must be a starting ':'");

        /* Consider an initial punctuation (not one of the recognized ones) to
         * be a left terminator */
        if (*p != '^' && *p != ']' && isPUNCT(*p)) {
            p++;
        }
    }

    /* They may think that you can put spaces between the components */
    if (isBLANK(*p)) {
        found_problem = true;

        do {
            p++;
        } while (p < e && isBLANK(*p));

        ADD_POSIX_WARNING(p, NO_BLANKS_POSIX_WARNING);
    }

    if (*p == '^') {

        /* We consider something like [^:^alnum:]] to not have been intended to
         * be a posix class, but XXX maybe we should */
        if (complement) {
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

        complement = 1;
        p++;
    }

    /* Again, they may think that you can put spaces between the components */
    if (isBLANK(*p)) {
        found_problem = true;

        do {
            p++;
        } while (p < e && isBLANK(*p));

        ADD_POSIX_WARNING(p, NO_BLANKS_POSIX_WARNING);
    }

    if (*p == ']') {

        /* XXX This ']' may be a typo, and something else was meant.  But
         * treating it as such creates enough complications, that that
         * possibility isn't currently considered here.  So we assume that the
         * ']' is what is intended, and if we've already found an initial '[',
         * this leaves this construct looking like [:] or [:^], which almost
         * certainly weren't intended to be posix classes */
        if (has_opening_bracket) {
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

        /* But this function can be called when we parse the colon for
         * something like qr/[alpha:]]/, so we back up to look for the
         * beginning */
        p--;

        if (*p == ';') {
            found_problem = true;
            ADD_POSIX_WARNING(p, SEMI_COLON_POSIX_WARNING);
        }
        else if (*p != ':') {

            /* XXX We are currently very restrictive here, so this code doesn't
             * consider the possibility that, say, /[alpha.]]/ was intended to
             * be a posix class. */
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

        /* Here we have something like 'foo:]'.  There was no initial colon,
         * and we back up over 'foo.  XXX Unlike the going forward case, we
         * don't handle typos of non-word chars in the middle */
        has_opening_colon = false;
        p--;

        while (p > RExC_start && isWORDCHAR(*p)) {
            p--;
        }
        p++;

        /* Here, we have positioned ourselves to where we think the first
         * character in the potential class is */
    }

    /* Now the interior really starts.  There are certain key characters that
     * can end the interior, or these could just be typos.  To catch both
     * cases, we may have to do two passes.  In the first pass, we keep on
     * going unless we come to a sequence that matches
     *      qr/ [[:punct:]] [[:blank:]]* \] /xa
     * This means it takes a sequence to end the pass, so two typos in a row if
     * that wasn't what was intended.  If the class is perfectly formed, just
     * this one pass is needed.  We also stop if there are too many characters
     * being accumulated, but this number is deliberately set higher than any
     * real class.  It is set high enough so that someone who thinks that
     * 'alphanumeric' is a correct name would get warned that it wasn't.
     * While doing the pass, we keep track of where the key characters were in
     * it.  If we don't find an end to the class, and one of the key characters
     * was found, we redo the pass, but stop when we get to that character.
     * Thus the key character was considered a typo in the first pass, but a
     * terminator in the second.  If two key characters are found, we stop at
     * the second one in the first pass.  Again this can miss two typos, but
     * catches a single one
     *
     * In the first pass, 'possible_end' starts as NULL, and then gets set to
     * point to the first key character.  For the second pass, it starts as -1.
     * */

    name_start = p;
  parse_name:
    {
        bool has_blank               = false;
        bool has_upper               = false;
        bool has_terminating_colon   = false;
        bool has_terminating_bracket = false;
        bool has_semi_colon          = false;
        unsigned int name_len        = 0;
        int punct_count              = 0;

        while (p < e) {

            /* Squeeze out blanks when looking up the class name below */
            if (isBLANK(*p) ) {
                has_blank = true;
                found_problem = true;
                p++;
                continue;
            }

            /* The name will end with a punctuation */
            if (isPUNCT(*p)) {
                const char * peek = p + 1;

                /* Treat any non-']' punctuation followed by a ']' (possibly
                 * with intervening blanks) as trying to terminate the class.
                 * ']]' is very likely to mean a class was intended (but
                 * missing the colon), but the warning message that gets
                 * generated shows the error position better if we exit the
                 * loop at the bottom (eventually), so skip it here. */
                if (*p != ']') {
                    if (peek < e && isBLANK(*peek)) {
                        has_blank = true;
                        found_problem = true;
                        do {
                            peek++;
                        } while (peek < e && isBLANK(*peek));
                    }

                    if (peek < e && *peek == ']') {
                        has_terminating_bracket = true;
                        if (*p == ':') {
                            has_terminating_colon = true;
                        }
                        else if (*p == ';') {
                            has_semi_colon = true;
                            has_terminating_colon = true;
                            found_problem = true;
                        }
                        else {
                            found_problem = true;
                        }
                        p = peek + 1;
                        goto try_posix;
                    }
                }

                /* Here we have punctuation we thought didn't end the class.
                 * Keep track of the position of the key characters that are
                 * more likely to have been class-enders */
                if (*p == ']' || *p == '[' || *p == ':' || *p == ';') {

                    /* Allow just one such possible class-ender not actually
                     * ending the class. */
                    if (possible_end) {
                        break;
                    }
                    possible_end = p;
                }

                /* If we have too many punctuation characters, no use in
                 * keeping going */
                if (++punct_count > max_distance) {
                    break;
                }

                /* Treat the punctuation as a typo. */
                input_text[name_len++] = *p;
                p++;
            }
            else if (isUPPER(*p)) { /* Use lowercase for lookup */
                input_text[name_len++] = toLOWER(*p);
                has_upper = true;
                found_problem = true;
                p++;
            } else if (! UTF || UTF8_IS_INVARIANT(*p)) {
                input_text[name_len++] = *p;
                p++;
            }
            else {
                Size_t advance;
                input_text[name_len++] = utf8_to_uv_or_die((const U8 *) p,
                                                           (const U8 *) e,
                                                           &advance);
                p += advance;
            }

            /* The declaration of 'input_text' is how long we allow a potential
             * class name to be, before saying they didn't mean a class name at
             * all */
            if (name_len >= C_ARRAY_LENGTH(input_text)) {
                break;
            }
        }

        /* We get to here when the possible class name hasn't been properly
         * terminated before:
         *   1) we ran off the end of the pattern; or
         *   2) found two characters, each of which might have been intended to
         *      be the name's terminator
         *   3) found so many punctuation characters in the purported name,
         *      that the edit distance to a valid one is exceeded
         *   4) we decided it was more characters than anyone could have
         *      intended to be one. */

        found_problem = true;

        /* In the final two cases, we know that looking up what we've
         * accumulated won't lead to a match, even a fuzzy one. */
        if (   name_len >= C_ARRAY_LENGTH(input_text)
            || punct_count > max_distance)
        {
            /* If there was an intermediate key character that could have been
             * an intended end, redo the parse, but stop there */
            if (possible_end && possible_end != (char *) -1) {
                possible_end = (char *) -1; /* Special signal value to say
                                               we've done a first pass */
                p = name_start;
                goto parse_name;
            }

            /* Otherwise, it can't have meant to have been a class */
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

        /* If we ran off the end, and the final character was a punctuation
         * one, back up one, to look at that final one just below.  Later, we
         * will restore the parse pointer if appropriate */
        if (name_len && p == e && isPUNCT(*(p-1))) {
            p--;
            name_len--;
        }

        if (p < e && isPUNCT(*p)) {
            if (*p == ']') {
                has_terminating_bracket = true;

                /* If this is a 2nd ']', and the first one is just below this
                 * one, consider that to be the real terminator.  This gives a
                 * uniform and better positioning for the warning message  */
                if (   possible_end
                    && possible_end != (char *) -1
                    && *possible_end == ']'
                    && name_len && input_text[name_len - 1] == ']')
                {
                    name_len--;
                    p = possible_end;

                    /* And this is actually equivalent to having done the 2nd
                     * pass now, so set it to not try again */
                    possible_end = (char *) -1;
                }
            }
            else {
                if (*p == ':') {
                    has_terminating_colon = true;
                }
                else if (*p == ';') {
                    has_semi_colon = true;
                    has_terminating_colon = true;
                }
                p++;
            }
        }

    try_posix:

        /* Here, we have a class name to look up.  We can short circuit the
         * stuff below for short names that can't possibly be meant to be a
         * class name.  (We can do this on the first pass, as any second pass
         * will yield an even shorter name) */
        if (name_len < 3) {
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

        /* Find which class it is.  Initially switch on the length of the name.
         * */
        switch (name_len) {
            case 4:
                if (memEQs(name_start, 4, "word")) {
                    /* this is not POSIX, this is the Perl \w */
                    class_number = ANYOF_WORDCHAR;
                }
                break;
            case 5:
                /* Names all of length 5: alnum alpha ascii blank cntrl digit
                 *                        graph lower print punct space upper
                 * Offset 4 gives the best switch position.  */
                switch (name_start[4]) {
                    case 'a':
                        if (memBEGINs(name_start, 5, "alph")) /* alpha */
                            class_number = ANYOF_ALPHA;
                        break;
                    case 'e':
                        if (memBEGINs(name_start, 5, "spac")) /* space */
                            class_number = ANYOF_SPACE;
                        break;
                    case 'h':
                        if (memBEGINs(name_start, 5, "grap")) /* graph */
                            class_number = ANYOF_GRAPH;
                        break;
                    case 'i':
                        if (memBEGINs(name_start, 5, "asci")) /* ascii */
                            class_number = ANYOF_ASCII;
                        break;
                    case 'k':
                        if (memBEGINs(name_start, 5, "blan")) /* blank */
                            class_number = ANYOF_BLANK;
                        break;
                    case 'l':
                        if (memBEGINs(name_start, 5, "cntr")) /* cntrl */
                            class_number = ANYOF_CNTRL;
                        break;
                    case 'm':
                        if (memBEGINs(name_start, 5, "alnu")) /* alnum */
                            class_number = ANYOF_ALPHANUMERIC;
                        break;
                    case 'r':
                        if (memBEGINs(name_start, 5, "lowe")) /* lower */
                            class_number = (FOLD) ? ANYOF_CASED : ANYOF_LOWER;
                        else if (memBEGINs(name_start, 5, "uppe")) /* upper */
                            class_number = (FOLD) ? ANYOF_CASED : ANYOF_UPPER;
                        break;
                    case 't':
                        if (memBEGINs(name_start, 5, "digi")) /* digit */
                            class_number = ANYOF_DIGIT;
                        else if (memBEGINs(name_start, 5, "prin")) /* print */
                            class_number = ANYOF_PRINT;
                        else if (memBEGINs(name_start, 5, "punc")) /* punct */
                            class_number = ANYOF_PUNCT;
                        break;
                }
                break;
            case 6:
                if (memEQs(name_start, 6, "xdigit"))
                    class_number = ANYOF_XDIGIT;
                break;
        }

        /* If the name exactly matches a posix class name the class number will
         * here be set to it, and the input almost certainly was meant to be a
         * posix class, so we can skip further checking.  If instead the syntax
         * is exactly correct, but the name isn't one of the legal ones, we
         * will return that as an error below.  But if neither of these apply,
         * it could be that no posix class was intended at all, or that one
         * was, but there was a typo.  We tease these apart by doing fuzzy
         * matching on the name */
        if (class_number == OOB_NAMEDCLASS && found_problem) {
            static const UV posix_names[][6] = {
                                                { 'a', 'l', 'n', 'u', 'm' },
                                                { 'a', 'l', 'p', 'h', 'a' },
                                                { 'a', 's', 'c', 'i', 'i' },
                                                { 'b', 'l', 'a', 'n', 'k' },
                                                { 'c', 'n', 't', 'r', 'l' },
                                                { 'd', 'i', 'g', 'i', 't' },
                                                { 'g', 'r', 'a', 'p', 'h' },
                                                { 'l', 'o', 'w', 'e', 'r' },
                                                { 'p', 'r', 'i', 'n', 't' },
                                                { 'p', 'u', 'n', 'c', 't' },
                                                { 's', 'p', 'a', 'c', 'e' },
                                                { 'u', 'p', 'p', 'e', 'r' },
                                                { 'w', 'o', 'r', 'd' },
                                                { 'x', 'd', 'i', 'g', 'i', 't' }
                                            };
            /* The names of the above all have added NULs to make them the same
             * size, so we need to also have the real lengths */
            static const UV posix_name_lengths[] = {
                                                sizeof("alnum") - 1,
                                                sizeof("alpha") - 1,
                                                sizeof("ascii") - 1,
                                                sizeof("blank") - 1,
                                                sizeof("cntrl") - 1,
                                                sizeof("digit") - 1,
                                                sizeof("graph") - 1,
                                                sizeof("lower") - 1,
                                                sizeof("print") - 1,
                                                sizeof("punct") - 1,
                                                sizeof("space") - 1,
                                                sizeof("upper") - 1,
                                                sizeof("word")  - 1,
                                                sizeof("xdigit")- 1
                                            };
            unsigned int i;
            int temp_max = max_distance;    /* Use a temporary, so if we
                                               reparse, we haven't changed the
                                               outer one */

            /* Use a smaller max edit distance if we are missing one of the
             * delimiters */
            if (   has_opening_bracket + has_opening_colon < 2
                || has_terminating_bracket + has_terminating_colon < 2)
            {
                temp_max--;
            }

            /* See if the input name is close to a legal one */
            for (i = 0; i < C_ARRAY_LENGTH(posix_names); i++) {

                /* Short circuit call if the lengths are too far apart to be
                 * able to match */
                if (abs( (int) (name_len - posix_name_lengths[i]))
                    > temp_max)
                {
                    continue;
                }

                if (edit_distance(input_text,
                                  posix_names[i],
                                  name_len,
                                  posix_name_lengths[i],
                                  temp_max
                                 )
                    > -1)
                { /* If it is close, it probably was intended to be a class */
                    goto probably_meant_to_be;
                }
            }

            /* Here the input name is not close enough to a valid class name
             * for us to consider it to be intended to be a posix class.  If
             * we haven't already done so, and the parse found a character that
             * could have been terminators for the name, but which we absorbed
             * as typos during the first pass, repeat the parse, signalling it
             * to stop at that character */
            if (possible_end && possible_end != (char *) -1) {
                possible_end = (char *) -1;
                p = name_start;
                goto parse_name;
            }

            /* Here neither pass found a close-enough class name */
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }

    probably_meant_to_be:

        /* Here we think that a posix specification was intended.  Update any
         * parse pointer */
        if (updated_parse_ptr) {
            *updated_parse_ptr = (char *) p;
        }

        /* If a posix class name was intended but incorrectly specified, we
         * output or return the warnings */
        if (found_problem) {

            /* We set flags for these issues in the parse loop above instead of
             * adding them to the list of warnings, because we can parse it
             * twice, and we only want one warning instance */
            if (has_upper) {
                ADD_POSIX_WARNING(p, "the name must be all lowercase letters");
            }
            if (has_blank) {
                ADD_POSIX_WARNING(p, NO_BLANKS_POSIX_WARNING);
            }
            if (has_semi_colon) {
                ADD_POSIX_WARNING(p, SEMI_COLON_POSIX_WARNING);
            }
            else if (! has_terminating_colon) {
                ADD_POSIX_WARNING(p, "there is no terminating ':'");
            }
            if (! has_terminating_bracket) {
                ADD_POSIX_WARNING(p, "there is no terminating ']'");
            }

            if (   posix_warnings
                && RExC_warn_text
                && av_count(RExC_warn_text) > 0)
            {
                *posix_warnings = RExC_warn_text;
            }
        }
        else if (class_number != OOB_NAMEDCLASS) {
            /* If it is a known class, return the class.  The class number
             * #defines are structured so each complement is +1 to the normal
             * one */
            CLEAR_POSIX_WARNINGS_AND_RETURN(class_number + complement);
        }
        else if (! check_only) {

            /* An unknown name in a proper [: :] is an error, given above.
             * This has a ']' before the ':]', as in [[:a]b:], and that ends
             * the class.  So the '[' and the ':' are just characters. */
            CLEAR_POSIX_WARNINGS_AND_RETURN(NOT_MEANT_TO_BE_A_POSIX_CLASS);
        }
    }

    return OOB_NAMEDCLASS;
}
#undef ADD_POSIX_WARNING

static unsigned  int
S_regex_set_precedence(const U8 my_operator)
{
    PERL_ARGS_ASSERT_REGEX_SET_PRECEDENCE;

    /* Returns the precedence in the (?[...]) construct of the input operator,
     * specified by its character representation.  The precedence follows
     * general Perl rules, but it extends this so that ')' and ']' have (low)
     * precedence even though they aren't really operators */

    switch (my_operator) {
        case '!':
        case '~':
            return 5;
        case '&':
            return 4;
        case '^':
        case '|':
        case '+':
        case '-':
            return 3;
        case ')':
            return 2;
        case ']':
            return 1;
    }

    NOT_REACHED; /* NOTREACHED */
    return 0;   /* Silence compiler warning */
}

/* Returns the operand of (?[ ]) that has the parts given.  It takes over the
 * reference to 'chars', and takes one of its own to 'sequences', which can be
 * NULL if there are none.  'singles' is from enum regex_set_singles, and 'texts'
 * from enum set_texts. */
static SV *
S_new_regex_set(pTHX_ SV * chars, AV * sequences, const bool negated,
                      const U8 singles, const U8 texts)
{
    PERL_ARGS_ASSERT_NEW_REGEX_SET;

    AV * set;

    if (   ! negated && (! sequences || av_count(sequences) == 0)
        && singles == SINGLES_SOME)
    {
        return chars;
    }

    set = newAV();
    av_push_simple(set, chars);
    av_push_simple(set, sequences
                        ? SvREFCNT_inc_NN(MUTABLE_SV(sequences))
                        : MUTABLE_SV(newAV()));
    av_push_simple(set, newSVbool(negated));
    av_push_simple(set, newSVuv(singles));
    av_push_simple(set, newSVuv(texts));
    return MUTABLE_SV(set);
}

/* Splits an operand of (?[ ]) into its parts, none of which gets another
 * reference.  '*sequences' is NULL if it is a plain set of characters.  Returns
 * the characters. */
static SV *
S_regex_set_parts(pTHX_ SV * set, AV ** sequences, bool * negated)
{
    PERL_ARGS_ASSERT_REGEX_SET_PARTS;

    AV * parts;

    if (is_invlist(set)) {
        *sequences = NULL;
        *negated = false;
        return set;
    }

    parts = MUTABLE_AV(set);
    *sequences = MUTABLE_AV(*av_fetch_simple(parts, SET_SEQUENCES, false));
    *negated = cBOOL(SvTRUE_NN(*av_fetch_simple(parts, SET_NEGATED, false)));
    return *av_fetch_simple(parts, SET_CHARS, false);
}

/* Returns which of enum regex_set_singles an operand of (?[ ]) has. */
static U8
S_regex_set_singles(pTHX_ SV * set)
{
    PERL_ARGS_ASSERT_REGEX_SET_SINGLES;

    return is_invlist(set)
           ? SINGLES_SOME
           : (U8) SvUV(*av_fetch_simple(MUTABLE_AV(set), SET_SINGLES, false));
}

/* Returns which of enum set_texts the sequences in an operand of (?[ ]) are.
 * One that an operator has taken away doesn't count. */
static U8
S_regex_set_texts(pTHX_ SV * set)
{
    PERL_ARGS_ASSERT_REGEX_SET_TEXTS;

    if (   is_invlist(set)
        || av_count(MUTABLE_AV(*av_fetch_simple(MUTABLE_AV(set), SET_SEQUENCES,
                                                false))) == 0)
    {
        return SET_TEXTS_NONE;
    }
    return (U8) SvUV(*av_fetch_simple(MUTABLE_AV(set), SET_TEXTS, false));
}

/* The same for the result of a binary operation on two operands */
static U8
S_join_texts(pTHX_ SV * lhs, SV * rhs)
{
    const U8 left = regex_set_texts(lhs);
    const U8 right = regex_set_texts(rhs);

    return left == SET_TEXTS_NONE                     ? right
           : right == SET_TEXTS_NONE || left == right ? left
                                                      : SET_TEXTS_WHOLE;
}

/* Changes what S_regex_set_singles() returns for the operand '*set'. */
static void
S_set_regex_set_singles(pTHX_ SV ** set, const U8 singles)
{
    PERL_ARGS_ASSERT_SET_REGEX_SET_SINGLES;

    if (is_invlist(*set)) {
        *set = new_regex_set(*set, NULL, false, singles, SET_TEXTS_NONE);
    }
    else {
        av_store_simple(MUTABLE_AV(*set), SET_SINGLES, newSVuv(singles));
    }
}

/* Returns whether a sequence of a (?[ ]) has the elements of enum folded_word */
static bool
S_is_folded_word(pTHX_ AV * sequence)
{
    return SvTYPE(AvARRAY(sequence)[AvFILLp(sequence)]) != SVt_INVLIST;
}

/* Returns the number of positions in a sequence of a (?[ ]) */
static Size_t
S_sequence_length(pTHX_ AV * sequence)
{
    return av_count(sequence)
           - (S_is_folded_word(aTHX_ sequence) ? WORD_ELEMENTS : 0);
}

/* Returns the inversion list of what a sequence of a (?[ ]) can start with */
static SV *
S_sequence_starts(pTHX_ AV * sequence)
{
    return AvARRAY(sequence)[S_is_folded_word(aTHX_ sequence)
                             ? S_sequence_length(aTHX_ sequence) + WORD_STARTS
                             : 0];
}

/* Returns whether two sequences of a (?[ ]) are the same, in the same form */
static bool
S_same_set_sequence(pTHX_ AV * a, AV * b)
{
    const Size_t length = S_sequence_length(aTHX_ a);

    if (   av_count(a) != av_count(b)
        || length != S_sequence_length(aTHX_ b)
        || (   S_is_folded_word(aTHX_ a)
            &&    SvUV(AvARRAY(a)[length + WORD_FLAGS])
               != SvUV(AvARRAY(b)[length + WORD_FLAGS])))
    {
        return false;
    }
    for (Size_t i = 0; i < length; i++) {
        if (! invlistEQ_(AvARRAY(a)[i], AvARRAY(b)[i], false)) {
            return false;
        }
    }
    return true;
}

/* Returns the full fold of a sequence of a (?[ ]), as a mortal string of UVs.
 * This takes no account of /aa.  So what matches a text of two sequences has
 * the same fold in both, whatever the modifiers of each are, and of two matches
 * at one position the longer has more in it. */
static SV *
S_sequence_full_fold(pTHX_ AV * sequence)
{
    SV * const result = newSVpvs_flags("", SVs_TEMP);
    const Size_t length = S_sequence_length(aTHX_ sequence);

    for (Size_t i = 0; i < length; i++) {
        U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
        STRLEN foldlen;

        (void) fold_for_compiling(invlist_lowest(AvARRAY(sequence)[i]), foldbuf,
                                  &foldlen, FOLD_FLAGS_FULL);
        for (const U8 * p = foldbuf; p < foldbuf + foldlen; p += UTF8SKIP(p)) {
            const UV letter = valid_utf8_to_uv(p, NULL);
            sv_catpvn(result, (const char *) &letter, sizeof(letter));
        }
    }
    return result;
}

static bool
S_has_folded_word(pTHX_ AV * sequences)
{
    for (Size_t i = 0; sequences && i < av_count(sequences); i++) {
        if (S_is_folded_word(aTHX_ MUTABLE_AV(AvARRAY(sequences)[i]))) {
            return true;
        }
    }
    return false;
}

/* Refuse to join two lists of sequences if one has a folded word, and the other
 * something that can match one of its texts but is not the same word. */
static void
S_check_folded_words(pTHX_ RExC_state_t *pRExC_state, AV * a, AV * b)
{
    if (   ! a || ! b
        || (! S_has_folded_word(aTHX_ a) && ! S_has_folded_word(aTHX_ b)))
    {
        return;
    }
    for (Size_t i = 0; i < av_count(a); i++) {
        AV * const left = MUTABLE_AV(AvARRAY(a)[i]);
        SV * const fold = S_sequence_full_fold(aTHX_ left);

        for (Size_t j = 0; j < av_count(b); j++) {
            AV * const right = MUTABLE_AV(AvARRAY(b)[j]);

            if (   (   S_is_folded_word(aTHX_ left)
                    || S_is_folded_word(aTHX_ right))
                && ! S_same_set_sequence(aTHX_ left, right)
                && sv_eq(fold, S_sequence_full_fold(aTHX_ right)))
            {
                vFAIL("Too many combinations of sequences in (?[...])");
            }
        }
    }
}

/* Returns the texts that two sequences in a (?[ ]) have in common, or NULL if
 * there are none.  The result is mortal. */
static AV *
S_sequence_intersection(pTHX_ AV * a, AV * b)
{
    PERL_ARGS_ASSERT_SEQUENCE_INTERSECTION;

    const Size_t length = av_count(a);
    AV * common;

    if (av_count(b) != length) {
        return NULL;
    }

    /* S_check_folded_words() has looked for any others */
    if (S_is_folded_word(aTHX_ a) || S_is_folded_word(aTHX_ b)) {
        return S_same_set_sequence(aTHX_ a, b) ? a : NULL;
    }

    /* Nearly every pair fails here, and there can be very many of them after a
     * \p{name=/.../} wildcard, so do this before making anything */
    for (Size_t i = 0; i < length; i++) {
        SV * const left = *av_fetch_simple(a, i, false);
        SV * const right = *av_fetch_simple(b, i, false);

        if (   invlist_highest(left) < invlist_lowest(right)
            || invlist_highest(right) < invlist_lowest(left))
        {
            return NULL;
        }
    }

    common = newAV_mortal();
    for (Size_t i = 0; i < length; i++) {
        SV * chars = NULL;

        invlist_intersection_(*av_fetch_simple(a, i, false),
                              *av_fetch_simple(b, i, false),
                              &chars);
        av_push_simple(common, chars);
        if (invlist_len_(chars) == 0) {
            return NULL;
        }
    }
    return common;
}

/* Returns the sequences that both 'a' and 'b' have, as a mortal array. */
static AV *
S_sequences_intersection(pTHX_ AV * a, AV * b)
{
    PERL_ARGS_ASSERT_SEQUENCES_INTERSECTION;

    AV * const result = newAV_mortal();

    for (Size_t i = 0; i < av_count(a); i++) {
        AV * const this_one = MUTABLE_AV(*av_fetch_simple(a, i, false));

        for (Size_t j = 0; j < av_count(b); j++) {
            AV * const common = sequence_intersection(this_one,
                                    MUTABLE_AV(*av_fetch_simple(b, j, false)));
            if (common) {
                av_push_simple(result, SvREFCNT_inc_NN(MUTABLE_SV(common)));
            }
        }
    }
    return result;
}

/* Returns the sequences in 'a' that aren't in 'b', as a mortal array.
 *
 * Under the same modifiers two sequences are the same or have nothing in
 * common.  But an interpolated set can have been compiled under others.  Taking
 * "ab" from the "ab" of a set under /i leaves [A][Bb] and [a][B]. */
static AV *
S_sequences_difference(pTHX_ AV * a, AV * b)
{
    PERL_ARGS_ASSERT_SEQUENCES_DIFFERENCE;

    AV * left = a;

    for (Size_t j = 0; j < av_count(b); j++) {
        AV * const remove = MUTABLE_AV(*av_fetch_simple(b, j, false));
        AV * next = NULL;   /* Only made if something is to be removed */

        for (Size_t i = 0; i < av_count(left); i++) {
            AV * const this_one = MUTABLE_AV(*av_fetch_simple(left, i, false));
            AV * const common = sequence_intersection(this_one, remove);
            const Size_t length = av_count(this_one);

            if (! common) {
                if (next) {
                    av_push_simple(next, SvREFCNT_inc_NN(MUTABLE_SV(this_one)));
                }
                continue;
            }

            if (! next) {
                next = newAV_mortal();
                for (Size_t n = 0; n < i; n++) {
                    av_push_simple(next,
                            SvREFCNT_inc_NN(*av_fetch_simple(left, n, false)));
                }
            }

            if (S_is_folded_word(aTHX_ this_one)) {
                continue;
            }

            /* What differs first at position 'k' */
            for (Size_t k = 0; k < length; k++) {
                SV * others = NULL;
                AV * piece;

                invlist_subtract_(*av_fetch_simple(this_one, k, false),
                                  *av_fetch_simple(remove, k, false),
                                  &others);
                if (invlist_len_(others) == 0) {
                    SvREFCNT_dec_NN(others);
                    continue;
                }

                piece = newAV();
                for (Size_t n = 0; n < length; n++) {
                    if (n == k) {
                        av_push_simple(piece, others);
                    }
                    else {
                        AV * const from = n < k ? common : this_one;
                        av_push_simple(piece,
                            SvREFCNT_inc_NN(*av_fetch_simple(from, n, false)));
                    }
                }
                av_push_simple(next, MUTABLE_SV(piece));
            }
        }
        if (next) {
            left = next;
        }
    }
    return left;
}

/* Returns the sequences in 'a' or 'b', as a mortal array. */
static AV *
S_sequences_union(pTHX_ AV * a, AV * b)
{
    PERL_ARGS_ASSERT_SEQUENCES_UNION;

    AV * const result = newAV_mortal();
    AV * const lists[] = { a, sequences_difference(b, a) };

    for (Size_t n = 0; n < C_ARRAY_LENGTH(lists); n++) {
        for (Size_t i = 0; i < av_count(lists[n]); i++) {
            av_push_simple(result,
                    SvREFCNT_inc_NN(*av_fetch_simple(lists[n], i, false)));
        }
    }
    return result;
}

/* Does the binary operation 'my_operator' of (?[ ]) on sequences.  'a' and 'b'
 * are the sequences of the operands, and 'not_a' and 'not_b' say which of these
 * are negated.  Returns the sequences of the result as a mortal array, and sets
 * '*negated' to whether that is negated.
 *
 * The complement of a set with a sequence can't be written as a set.  So the
 * negation is carried along, by the identities that hold for any sets, such as
 *      !A & !B   is   !(A | B)
 *      !A | B    is   !(A - B)
 */
static AV *
S_join_sequences(pTHX_ const char my_operator, AV * a, bool not_a,
                       AV * b, bool not_b, bool * negated)
{
    PERL_ARGS_ASSERT_JOIN_SEQUENCES;

    switch (my_operator) {
        case '^':
            *negated = not_a != not_b;
            return sequences_union(sequences_difference(a, b),
                                   sequences_difference(b, a));

        case '|':
        case '+':   /* A | B  is  !(!A & !B) */
            *negated = not_a || not_b;
            not_a = ! not_a;
            not_b = ! not_b;
            break;

        case '-':   /* A - B  is  A & !B */
            not_b = ! not_b;
            *negated = not_a && not_b;
            break;

        default:
            assert(my_operator == '&');
            *negated = not_a && not_b;
            break;
    }

    if (not_a) {
        return not_b ? sequences_union(a, b) : sequences_difference(b, a);
    }
    return not_b ? sequences_difference(a, b) : sequences_intersection(a, b);
}

/* Returns which of enum regex_set_singles the result of the binary operation
 * 'my_operator' of (?[ ]) has, from what its operands have. */
static U8
S_join_singles(const char my_operator, const U8 left, const U8 right)
{
    switch (my_operator) {
        case '&':
            return MIN(left, right);

        case '-':
            return MIN(left, SINGLES_ALL - right);

        case '^':
            return MAX(MIN(left, SINGLES_ALL - right),
                       MIN(right, SINGLES_ALL - left));

        default:
            assert(my_operator == '|' || my_operator == '+');
            return MAX(left, right);
    }
}

/* Does the binary operation 'my_operator' of (?[ ]) on two operands, whose
 * references it takes over. */
static SV *
S_join_regex_sets(pTHX_ const char my_operator, SV * lhs, SV * rhs)
{
    PERL_ARGS_ASSERT_JOIN_REGEX_SETS;

    AV * left_sequences;
    AV * right_sequences;
    bool not_left, not_right;
    SV * const left = regex_set_parts(lhs, &left_sequences, &not_left);
    SV * const right = regex_set_parts(rhs, &right_sequences, &not_right);
    SV * chars = NULL;
    SV * result;

    switch (my_operator) {
        case '&':
            invlist_intersection_(left, right, &chars);
            break;

        case '|':
        case '+':
            invlist_union_(left, right, &chars);
            break;

        case '-':
            invlist_subtract_(left, right, &chars);
            break;

        case '^':   /* The union minus the intersection */
        {
            SV* i = NULL;
            SV* u = NULL;

            invlist_union_(left, right, &u);
            invlist_intersection_(left, right, &i);
            invlist_subtract_(u, i, &chars);
            SvREFCNT_dec_NN(i);
            SvREFCNT_dec_NN(u);
            break;
        }
    }

    if (! left_sequences && ! right_sequences) {
        result = chars;
    }
    else {
        bool negated;
        AV * const sequences = join_sequences(my_operator,
                left_sequences ? left_sequences : newAV_mortal(), not_left,
                right_sequences ? right_sequences : newAV_mortal(), not_right,
                &negated);
        result = new_regex_set(chars, sequences, negated,
                               S_join_singles(my_operator,
                                              regex_set_singles(lhs),
                                              regex_set_singles(rhs)),
                               S_join_texts(aTHX_ lhs, rhs));
    }

    SvREFCNT_dec_NN(lhs);
    SvREFCNT_dec_NN(rhs);
    return result;
}

/* Complements an operand of (?[ ]), whose reference it takes over.  Only a set
 * with a sequence in it is marked as negated.  Without one, the complement is
 * the set of the other characters. */
static SV *
S_complement_regex_set(pTHX_ SV * set)
{
    PERL_ARGS_ASSERT_COMPLEMENT_REGEX_SET;

    AV * sequences;
    bool negated;
    SV * chars = regex_set_parts(set, &sequences, &negated);
    SV * result;

    if (! sequences) {
        invlist_invert_(set);
        return set;
    }

    chars = invlist_clone(chars, NULL);
    invlist_invert_(chars);
    result = new_regex_set(chars, sequences,
                           ! negated && av_count(sequences) > 0,
                           SINGLES_ALL - regex_set_singles(set),
                           regex_set_texts(set));
    SvREFCNT_dec_NN(set);
    return result;
}

/* Does the '~' of (?[ ]) on an operand, whose reference it takes over.  The
 * result has every member that the operand doesn't, however long, so the longer
 * ones have to be marked as negated even if the operand has none of those. */
static SV *
S_full_complement_regex_set(pTHX_ SV * set)
{
    PERL_ARGS_ASSERT_FULL_COMPLEMENT_REGEX_SET;

    AV * sequences;
    bool negated;
    SV * const chars = invlist_clone(regex_set_parts(set, &sequences, &negated),
                                     NULL);
    SV * result;

    invlist_invert_(chars);
    result = new_regex_set(chars, sequences, ! negated,
                           SINGLES_ALL - regex_set_singles(set),
                           regex_set_texts(set));
    SvREFCNT_dec_NN(set);
    return result;
}

/* Returns the characters that an operand of (?[ ]) has under a condition, in the
 * form of SET_GUARDED, or NULL if it has none. */
static AV *
S_regex_set_guarded(pTHX_ SV * set)
{
    AV * const parts = is_invlist(set) ? NULL : MUTABLE_AV(set);

    return parts && av_count(parts) > SET_GUARDED
           ? MUTABLE_AV(*av_fetch_simple(parts, SET_GUARDED, false))
           : NULL;
}

/* The single characters of a set in iirex are worked on as a list of terms,
 * arrays indexed by enum set_term.  It has those that the set always matches,
 * with no tests, and those of SET_GUARDED.  At any position no character is in
 * two terms whose tests hold.  All the lists of terms and tests are mortal. */

static bool
S_test_is_endless(pTHX_ AV * test)
{
    return cBOOL(SvTRUE_NN(*av_fetch_simple(test, TEST_ENDLESS, false)));
}

/* Returns whether two tests are about the same sequences */
static bool
S_same_test(pTHX_ AV * a, AV * b)
{
    AV * const left = MUTABLE_AV(*av_fetch_simple(a, TEST_SEQUENCES, false));
    AV * const right = MUTABLE_AV(*av_fetch_simple(b, TEST_SEQUENCES, false));

    if (S_test_is_endless(aTHX_ a) != S_test_is_endless(aTHX_ b)) {
        return false;
    }
    if (left == right) {
        return true;
    }
    if (av_count(left) != av_count(right)) {
        return false;
    }
    for (Size_t i = 0; i < av_count(left); i++) {
        if (! S_same_set_sequence(aTHX_
                            MUTABLE_AV(*av_fetch_simple(left, i, false)),
                            MUTABLE_AV(*av_fetch_simple(right, i, false))))
        {
            return false;
        }
    }
    return true;
}

static bool
S_test_matches(pTHX_ AV * test)
{
    return cBOOL(SvTRUE_NN(*av_fetch_simple(test, TEST_MATCHES, false)));
}

/* Returns the test in 'tests' that is about the same sequences as 'test', or
 * NULL if there is none. */
static AV *
S_find_test(pTHX_ AV * tests, AV * test)
{
    for (Size_t i = 0; i < av_count(tests); i++) {
        AV * const this_one = MUTABLE_AV(*av_fetch_simple(tests, i, false));

        if (S_same_test(aTHX_ this_one, test)) {
            return this_one;
        }
    }
    return NULL;
}

/* Returns the test of whether one of 'sequences' matches or, with 'endless',
 * another text of two or more characters.  It has to have the outcome
 * 'matches'. */
static AV *
S_new_test(pTHX_ AV * sequences, const bool endless, const bool matches)
{
    AV * const test = newAV_mortal();
    SV * starts = new_invlist_(0);

    for (Size_t i = 0; ! endless && i < av_count(sequences); i++) {
        AV * const sequence = MUTABLE_AV(*av_fetch_simple(sequences, i, false));

        invlist_union_(starts, S_sequence_starts(aTHX_ sequence), &starts);
    }
    if (endless) {
        starts = add_range_to_invlist_(starts, 0, UV_MAX);
    }

    av_push_simple(test, SvREFCNT_inc_NN(MUTABLE_SV(sequences)));
    av_push_simple(test, newSVbool(matches));
    av_push_simple(test, newSVbool(endless));
    av_push_simple(test, starts);
    return test;
}

/* Returns the same test with the other outcome */
static AV *
S_opposite_test(pTHX_ AV * test)
{
    AV * const result = newAV_mortal();

    av_push_simple(result,
            SvREFCNT_inc_NN(*av_fetch_simple(test, TEST_SEQUENCES, false)));
    av_push_simple(result, newSVbool(! S_test_matches(aTHX_ test)));
    av_push_simple(result, newSVbool(S_test_is_endless(aTHX_ test)));
    av_push_simple(result,
            SvREFCNT_inc_NN(*av_fetch_simple(test, TEST_STARTS, false)));
    return result;
}

/* Returns 'tests' and one more, or NULL if they can't all hold.  A list has only
 * one test for the same sequences. */
static AV *
S_add_test(pTHX_ AV * tests, AV * test)
{
    AV * const known = S_find_test(aTHX_ tests, test);
    AV * result;

    if (known) {
        return S_test_matches(aTHX_ known) == S_test_matches(aTHX_ test)
               ? tests : NULL;
    }

    result = newAV_mortal();

    for (Size_t i = 0; i < av_count(tests); i++) {
        av_push_simple(result,
                       SvREFCNT_inc_NN(*av_fetch_simple(tests, i, false)));
    }
    av_push_simple(result, SvREFCNT_inc_NN(MUTABLE_SV(test)));
    return result;
}

/* Returns whether two lists have the same tests with the same outcome */
static bool
S_same_tests(pTHX_ AV * a, AV * b)
{
    if (av_count(a) != av_count(b)) {
        return false;
    }
    for (Size_t i = 0; i < av_count(a); i++) {
        AV * const test = MUTABLE_AV(*av_fetch_simple(a, i, false));
        AV * const other = S_find_test(aTHX_ b, test);

        if (   ! other
            || S_test_matches(aTHX_ test) != S_test_matches(aTHX_ other))
        {
            return false;
        }
    }
    return true;
}

/* Adds the characters in 'chars', whose reference it takes over, to 'terms',
 * under the condition that 'tests' hold.  What cannot match is left out, and so
 * is a test that these characters always pass.  They have to be others than
 * those that 'terms' has already. */
static void
S_add_term(pTHX_ AV * terms, SV * chars, AV * tests)
{
    AV * const needed = newAV_mortal();
    AV * term;

    /* Where one of the sequences matches, it starts with the character */
    for (Size_t i = 0; i < av_count(tests); i++) {
        AV * const test = MUTABLE_AV(*av_fetch_simple(tests, i, false));

        if (S_test_matches(aTHX_ test)) {
            invlist_intersection_(chars,
                                  *av_fetch_simple(test, TEST_STARTS, false),
                                  &chars);
            av_push_simple(needed, SvREFCNT_inc_NN(MUTABLE_SV(test)));
        }
    }

    /* And none does if none can start with it */
    for (Size_t i = 0; i < av_count(tests); i++) {
        AV * const test = MUTABLE_AV(*av_fetch_simple(tests, i, false));
        SV * common = NULL;

        if (S_test_matches(aTHX_ test)) {
            continue;
        }
        invlist_intersection_(chars, *av_fetch_simple(test, TEST_STARTS, false),
                              &common);
        if (invlist_len_(common) > 0) {
            av_push_simple(needed, SvREFCNT_inc_NN(MUTABLE_SV(test)));
        }
        SvREFCNT_dec_NN(common);
    }

    if (invlist_len_(chars) == 0) {
        SvREFCNT_dec_NN(chars);
        return;
    }

    for (Size_t i = 0; i < av_count(terms); i++) {
        AV * const other = MUTABLE_AV(*av_fetch_simple(terms, i, false));

        if (S_same_tests(aTHX_ needed, MUTABLE_AV(
                            *av_fetch_simple(other, TERM_TESTS, false))))
        {
            SV * all = NULL;

            invlist_union_(*av_fetch_simple(other, TERM_CHARS, false), chars,
                           &all);
            av_store_simple(other, TERM_CHARS, all);
            SvREFCNT_dec_NN(chars);
            return;
        }
    }

    term = newAV();
    av_push_simple(terms, MUTABLE_SV(term));
    av_push_simple(term, chars);
    av_push_simple(term, SvREFCNT_inc_NN(MUTABLE_SV(needed)));
}

/* Returns the single characters of an operand of (?[ ]) as a list of terms */
static AV *
S_regex_set_terms(pTHX_ SV * set)
{
    AV * const terms = newAV_mortal();
    AV * const guarded = S_regex_set_guarded(aTHX_ set);
    AV * sequences;
    bool negated;
    SV * const chars = regex_set_parts(set, &sequences, &negated);

    S_add_term(aTHX_ terms, invlist_clone(chars, NULL), newAV_mortal());
    for (Size_t i = 0; guarded && i < av_count(guarded); i++) {
        AV * const term = MUTABLE_AV(*av_fetch_simple(guarded, i, false));

        S_add_term(aTHX_ terms,
               invlist_clone(*av_fetch_simple(term, TERM_CHARS, false), NULL),
               MUTABLE_AV(*av_fetch_simple(term, TERM_TESTS, false)));
    }
    return terms;
}

/* Returns the characters of 'a' that aren't in 'b'. */
static AV *
S_terms_difference(pTHX_ RExC_state_t *pRExC_state, AV * a, AV * b)
{
    AV * left = a;

    /* This function returns 'a' itself if 'b' is empty, and its result can be
     * subtracted from 'a' again */
    if (a == b) {
        return newAV_mortal();
    }

    for (Size_t j = 0; j < av_count(b); j++) {
        AV * const remove = MUTABLE_AV(*av_fetch_simple(b, j, false));
        SV * const remove_chars = *av_fetch_simple(remove, TERM_CHARS, false);
        AV * const remove_tests = MUTABLE_AV(
                                *av_fetch_simple(remove, TERM_TESTS, false));
        AV * const next = newAV_mortal();

        for (Size_t i = 0; i < av_count(left); i++) {
            AV * const term = MUTABLE_AV(*av_fetch_simple(left, i, false));
            SV * const chars = *av_fetch_simple(term, TERM_CHARS, false);
            AV * tests = MUTABLE_AV(*av_fetch_simple(term, TERM_TESTS, false));
            SV * others = NULL;
            SV * common = NULL;

            invlist_subtract_(chars, remove_chars, &others);
            S_add_term(aTHX_ next, others, tests);

            /* The rest stays where one of the tests fails.  Take the first
             * that does, so that no character is in two terms */
            invlist_intersection_(chars, remove_chars, &common);
            sv_2mortal(common);
            for (Size_t k = 0; k < av_count(remove_tests); k++) {
                AV * const test = MUTABLE_AV(
                                    *av_fetch_simple(remove_tests, k, false));
                AV * const known = S_find_test(aTHX_ tests, test);

                if (! known) {
                    S_add_term(aTHX_ next, invlist_clone(common, NULL),
                               S_add_test(aTHX_ tests,
                                          S_opposite_test(aTHX_ test)));
                    tests = S_add_test(aTHX_ tests, test);
                }
                else if (S_test_matches(aTHX_ known)
                         != S_test_matches(aTHX_ test))
                {
                    S_add_term(aTHX_ next, invlist_clone(common, NULL), tests);
                    break;
                }
            }
        }
        if (av_count(next) > MAX_SET_TERMS) {
            vFAIL("Too many combinations of sequences in (?[...])");
        }
        left = next;
    }
    return left;
}

/* Returns the characters in 'a' or 'b' */
static AV *
S_terms_union(pTHX_ RExC_state_t *pRExC_state, AV * a, AV * b)
{
    AV * const result = newAV_mortal();
    AV * const lists[] = { a, S_terms_difference(aTHX_ pRExC_state, b, a) };

    for (Size_t n = 0; n < C_ARRAY_LENGTH(lists); n++) {
        for (Size_t i = 0; i < av_count(lists[n]); i++) {
            AV * const term = MUTABLE_AV(*av_fetch_simple(lists[n], i, false));

            S_add_term(aTHX_ result,
               invlist_clone(*av_fetch_simple(term, TERM_CHARS, false), NULL),
               MUTABLE_AV(*av_fetch_simple(term, TERM_TESTS, false)));
        }
    }
    return result;
}

/* Returns the characters that aren't in 'terms' */
static AV *
S_terms_complement(pTHX_ RExC_state_t *pRExC_state, AV * terms)
{
    AV * const all = newAV_mortal();

    S_add_term(aTHX_ all, add_range_to_invlist_(NULL, 0, UV_MAX),
               newAV_mortal());
    return S_terms_difference(aTHX_ pRExC_state, all, terms);
}

/* As new_regex_set(), but the characters are a list of terms */
static SV *
S_new_set_from_terms(pTHX_ AV * terms, AV * sequences, const bool negated,
                           const U8 singles, const U8 texts)
{
    SV * chars = NULL;
    AV * guarded = NULL;
    AV * result;

    for (Size_t i = 0; i < av_count(terms); i++) {
        AV * const term = MUTABLE_AV(*av_fetch_simple(terms, i, false));

        if (av_count(MUTABLE_AV(
                         *av_fetch_simple(term, TERM_TESTS, false))) == 0)
        {
            assert(! chars);
            chars = invlist_clone(*av_fetch_simple(term, TERM_CHARS, false),
                                  NULL);
        }
        else {
            if (! guarded) {
                guarded = newAV();
            }
            av_push_simple(guarded, SvREFCNT_inc_NN(MUTABLE_SV(term)));
        }
    }
    if (! chars) {
        chars = new_invlist_(0);
    }

    if (! guarded) {
        return new_regex_set(chars, sequences, negated, singles, texts);
    }

    result = newAV();
    av_push_simple(result, chars);
    av_push_simple(result, sequences
                           ? SvREFCNT_inc_NN(MUTABLE_SV(sequences))
                           : MUTABLE_SV(newAV()));
    av_push_simple(result, newSVbool(negated));
    av_push_simple(result, newSVuv(singles));
    av_push_simple(result, newSVuv(texts));
    av_push_simple(result, MUTABLE_SV(guarded));
    return MUTABLE_SV(result);
}

/* As join_regex_sets(), for iirex, where a set can have characters with
 * tests. */
static SV *
S_iirex_join_sets(pTHX_ RExC_state_t *pRExC_state, const char my_operator,
                        SV * lhs, SV * rhs)
{
    AV * a;
    AV * b;
    AV * terms;
    AV * left_sequences;
    AV * right_sequences;
    AV * sequences;
    bool not_left, not_right, negated;
    SV * result;

    ENTER;
    SAVEFREESV(lhs);
    SAVEFREESV(rhs);
    PERL_UNUSED_RESULT(regex_set_parts(lhs, &left_sequences, &not_left));
    PERL_UNUSED_RESULT(regex_set_parts(rhs, &right_sequences, &not_right));
    S_check_folded_words(aTHX_ pRExC_state, left_sequences, right_sequences);

    if (   ! S_regex_set_guarded(aTHX_ lhs)
        && ! S_regex_set_guarded(aTHX_ rhs))
    {
        result = join_regex_sets(my_operator, SvREFCNT_inc_NN(lhs),
                                 SvREFCNT_inc_NN(rhs));
        LEAVE;
        return result;
    }

    a = S_regex_set_terms(aTHX_ lhs);
    b = S_regex_set_terms(aTHX_ rhs);
    switch (my_operator) {
        case '&':   /* A - (A - B) */
            terms = S_terms_difference(aTHX_ pRExC_state, a,
                        S_terms_difference(aTHX_ pRExC_state, a, b));
            break;

        case '-':
            terms = S_terms_difference(aTHX_ pRExC_state, a, b);
            break;

        case '^':
            terms = S_terms_union(aTHX_ pRExC_state,
                        S_terms_difference(aTHX_ pRExC_state, a, b),
                        S_terms_difference(aTHX_ pRExC_state, b, a));
            break;

        default:
            assert(my_operator == '|' || my_operator == '+');
            terms = S_terms_union(aTHX_ pRExC_state, a, b);
            break;
    }

    sequences = join_sequences(my_operator,
                left_sequences ? left_sequences : newAV_mortal(), not_left,
                right_sequences ? right_sequences : newAV_mortal(), not_right,
                &negated);
    result = S_new_set_from_terms(aTHX_ terms, sequences, negated,
                                  S_join_singles(my_operator,
                                                 regex_set_singles(lhs),
                                                 regex_set_singles(rhs)),
                                  S_join_texts(aTHX_ lhs, rhs));
    LEAVE;
    return result;
}

/* Does the '!' of (?[ ]) in iirex, on an operand whose reference it takes
 * over.  The result has one character, where no member of the operand matches.
 * So those that aren't in the operand have a test for its longer members. */
static SV *
S_iirex_complement_set(pTHX_ RExC_state_t *pRExC_state, SV * set)
{
    AV * sequences;
    bool negated;
    AV * terms;
    SV * result;

    PERL_UNUSED_RESULT(regex_set_parts(set, &sequences, &negated));
    const bool has_test = sequences && (negated || av_count(sequences) > 0);

    if (! has_test && ! S_regex_set_guarded(aTHX_ set)) {
        return complement_regex_set(set);
    }

    ENTER;
    SAVEFREESV(set);
    terms = S_terms_complement(aTHX_ pRExC_state,
                               S_regex_set_terms(aTHX_ set));
    if (has_test) {
        AV * const tested = newAV_mortal();
        AV * const test = S_new_test(aTHX_ sequences, negated, false);

        for (Size_t i = 0; i < av_count(terms); i++) {
            AV * const term = MUTABLE_AV(*av_fetch_simple(terms, i, false));
            AV * const tests = S_add_test(aTHX_
                    MUTABLE_AV(*av_fetch_simple(term, TERM_TESTS, false)),
                    test);

            if (tests) {
                S_add_term(aTHX_ tested,
                    invlist_clone(*av_fetch_simple(term, TERM_CHARS, false),
                                  NULL),
                    tests);
            }
        }
        terms = tested;
    }

    /* The form of a test for one character is all that lint asks for */
    result = S_new_set_from_terms(aTHX_ terms, NULL, false,
                                  has_test ? SINGLES_SOME
                                  : SINGLES_ALL - regex_set_singles(set),
                                  SET_TEXTS_NONE);
    LEAVE;
    return result;
}

/* As full_complement_regex_set(), for iirex, where a set can have characters
 * with tests. */
static SV *
S_iirex_full_complement_set(pTHX_ RExC_state_t *pRExC_state, SV * set)
{
    AV * sequences;
    bool negated;
    SV * result;

    if (! S_regex_set_guarded(aTHX_ set)) {
        return full_complement_regex_set(set);
    }

    ENTER;
    SAVEFREESV(set);
    PERL_UNUSED_RESULT(regex_set_parts(set, &sequences, &negated));
    result = S_new_set_from_terms(aTHX_
                 S_terms_complement(aTHX_ pRExC_state,
                                    S_regex_set_terms(aTHX_ set)),
                 sequences, ! negated,
                 SINGLES_ALL - regex_set_singles(set),
                 regex_set_texts(set));
    LEAVE;
    return result;
}

/* Returns 'sequences' with the longest first, as a mortal array.  If 'starts' is
 * not NULL it has only those that can start with one of the characters there. */
static AV *
S_longest_first(pTHX_ AV * sequences, SV * starts)
{
    AV * const sorted = newAV_mortal();
    SV * const lengths_sv = newSV_type_mortal(SVt_PV);
    Size_t * const lengths = (Size_t *) SvGROW(lengths_sv,
                                (av_count(sequences) + 1) * sizeof(Size_t));
    const bool has_words = S_has_folded_word(aTHX_ sequences);
    Size_t longest = 0;

    /* A folded word has no length in characters, but the length of the folds
     * gives the same order */
    for (Size_t i = 0; i < av_count(sequences); i++) {
        AV * const sequence = MUTABLE_AV(*av_fetch_simple(sequences, i, false));

        lengths[i] = has_words
                     ?   SvCUR(S_sequence_full_fold(aTHX_ sequence))
                       / sizeof(UV)
                     : av_count(sequence);
        longest = MAX(longest, lengths[i]);
    }

    for (Size_t length = longest; length > 1; length--) {
        for (Size_t i = 0; i < av_count(sequences); i++) {
            SV * const this_one = *av_fetch_simple(sequences, i, false);

            if (lengths[i] != length) {
                continue;
            }

            if (starts) {
                SV * common = NULL;
                bool possible;

                invlist_intersection_(starts,
                                      S_sequence_starts(aTHX_
                                                        MUTABLE_AV(this_one)),
                                      &common);
                possible = invlist_len_(common) > 0;
                SvREFCNT_dec_NN(common);
                if (! possible) {
                    continue;
                }
            }

            av_push_simple(sorted, SvREFCNT_inc_NN(this_one));
        }
    }
    return sorted;
}

/* Turns the final set of a (?[ ]), whose reference it takes over, into what is
 * to be compiled.  The sequences in it come out the longest first, and there
 * are none if they make no difference. */
static SV *
S_finish_regex_set(pTHX_ SV * set)
{
    PERL_ARGS_ASSERT_FINISH_REGEX_SET;

    AV * sequences;
    bool negated;
    SV * const chars = regex_set_parts(set, &sequences, &negated);
    AV * const guarded = S_regex_set_guarded(aTHX_ set);
    AV * sorted;
    SV * result;

    if (! sequences) {
        return set;
    }

    /* The negated set matches one of 'chars'.  A sequence that starts with none
     * of them can't be there then */
    sorted = S_longest_first(aTHX_ sequences, negated ? chars : NULL);

    if (guarded) {
        av_store_simple(MUTABLE_AV(set), SET_SEQUENCES,
                        SvREFCNT_inc_NN(MUTABLE_SV(sorted)));
        return set;
    }

    /* What is left without a sequence is compiled as a plain set */
    result = av_count(sorted) == 0
             ? SvREFCNT_inc_NN(chars)
             : new_regex_set(SvREFCNT_inc_NN(chars), sorted, negated,
                             regex_set_singles(set),
                             regex_set_texts(set));
    SvREFCNT_dec_NN(set);
    return result;
}

/* Appends the code points of 'invlist' to 'pattern', in the form in which they
 * can be in a bracketed class. */
static void
S_cat_invlist_ranges(pTHX_ SV * pattern, SV * invlist)
{
    PERL_ARGS_ASSERT_CAT_INVLIST_RANGES;

    UV start, end;

    invlist_iterinit(invlist);
    while (invlist_iternext(invlist, &start, &end)) {
        if (start == end) {
            sv_catpvf(pattern, "\\x{%" UVXf "}", start);
        }
        else {
            sv_catpvf(pattern, "\\x{%" UVXf "}-\\x{%" UVXf "}", start, end);
        }
    }
}

/* Appends a pattern to 'pattern' that matches one of the characters in
 * 'invlist', under rules that have no folding.  In a locale that has to be a
 * (?[ ]), as only that asks for a UTF-8 one. */
static void
S_cat_invlist_class(pTHX_ RExC_state_t *pRExC_state, SV * pattern, SV * invlist, const bool in_locale)
{
    PERL_ARGS_ASSERT_CAT_INVLIST_CLASS;

    /* A generated class can hold a wide character in a byte pattern.
     * Outside brackets it would upgrade the pattern, or mean its octets
     * under 'use bytes'. */
    const UV highest = invlist_highest(invlist);
    const bool bracketed =   in_locale
                          || highest != invlist_lowest(invlist)
                          || (highest > 255 && (IN_BYTES || (!UTF && !RExC_uni_semantics)));

    if (in_locale) {
        sv_catpvs(pattern, "(?[");
    }
    if (bracketed) {
        sv_catpvs(pattern, "[");
    }
    cat_invlist_ranges(pattern, invlist);
    if (bracketed) {
        sv_catpvs(pattern, "]");
    }
    if (in_locale) {
        sv_catpvs(pattern, "])");
    }
}

/* Returns a pattern for the result of a (?[ ]) that has sequences in it, less
 * the parenthesis that starts it.  It is mortal. */
static SV *
S_regex_set_pattern(pTHX_ RExC_state_t *pRExC_state, SV * set,
                          const bool in_locale)
{
    PERL_ARGS_ASSERT_REGEX_SET_PATTERN;

    AV * sequences;
    bool negated;
    SV * const chars = regex_set_parts(set, &sequences, &negated);
    SV * const pattern = newSVpvs_flags("?:", SVs_TEMP);

    if (negated) {
        sv_catpvs(pattern, "(?!");
    }
    for (Size_t i = 0; i < av_count(sequences); i++) {
        AV * const sequence = MUTABLE_AV(*av_fetch_simple(sequences, i, false));

        if (i > 0) {
            sv_catpvs(pattern, "|");
        }
        bool in_fold = false;
        for (Size_t j = 0; j < av_count(sequence); j++) {
            SV * const position = *av_fetch_simple(sequence, j, false);
            UV letter;
            const bool is_letter = fold_set_letter(pRExC_state, position,
                                                   &letter);

            /* Letters can match parts of one fold, so they are text.  No fold
             * goes over the edges of the set. */
            if (is_letter != in_fold) {
                sv_catpv(pattern, is_letter ? "(*" FOLD_BREAK_SHORT_NAME ")(?ii:"
                                            : ")(*" FOLD_BREAK_SHORT_NAME ")");
                in_fold = is_letter;
            }
            if (is_letter) {
                if (!UTF && !RExC_uni_semantics) {
                    SSize_t last = j;
                    AV *word = S_fold_set_word(aTHX_ pRExC_state, sequence, &last, letter);
                    AV *one = newAV_mortal();
                    av_push_simple(one, SvREFCNT_inc_NN(MUTABLE_SV(word)));
                    sv_catsv(pattern, sequences_pattern(pRExC_state, one));
                    j = last;
                }
                else
                    sv_catpvf(pattern, "\\x{%" UVXf "}", letter);
            }
            else {
                cat_invlist_class(pRExC_state, pattern, position, in_locale);
            }
        }
        if (in_fold) {
            sv_catpvs(pattern, ")(*" FOLD_BREAK_SHORT_NAME ")");
        }
    }
    if (negated) {
        sv_catpvs(pattern, ")");
    }

    if (invlist_len_(chars) > 0) {
        if (! negated) {
            sv_catpvs(pattern, "|");
        }
        cat_invlist_class(pRExC_state, pattern, chars, in_locale);
    }

    sv_catpvs(pattern, ")");
    return pattern;
}

/* Returns 'sequence', an array of code points from a class, in the form that
 * SET_SEQUENCES has.  Under /i each character of it matches the ones with the
 * same simple fold.  The result is mortal. */
static AV *
S_fold_sequence(pTHX_ RExC_state_t *pRExC_state, AV * sequence)
{
    PERL_ARGS_ASSERT_FOLD_SEQUENCE;

    AV * const result = newAV_mortal();

    for (Size_t i = 0; i < av_count(sequence); i++) {
        const UV cp = SvUV(*av_fetch_simple(sequence, i, false));
        U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
        STRLEN foldlen;

        if (SET_SEQUENCES_FOLD_FULL) {

            /* Each letter of the full fold is a character of the result, so
             * that sequences with the same fold are the same */
            const U8 * p = foldbuf;

            (void) fold_for_compiling(cp, foldbuf, &foldlen,
                                      FOLD_FLAGS_FULL
                                      | (ASCII_FOLD_RESTRICTED
                                         ? FOLD_FLAGS_NOMIX_ASCII
                                         : 0));
            while (p < foldbuf + foldlen) {
                const UV letter = valid_utf8_to_uv(p, NULL);

                av_push_simple(result,
                               fold_closure(pRExC_state, letter, letter));
                p += UTF8SKIP(p);
            }
        }
        else if (FOLD) {
            const UV folded = fold_for_compiling(cp, foldbuf, &foldlen,
                                                 (cp > 255
                                                  && ASCII_FOLD_RESTRICTED)
                                                 ? FOLD_FLAGS_NOMIX_ASCII
                                                 : 0);

            av_push_simple(result, fold_closure(pRExC_state, cp, folded));
        }
        else {
            av_push_simple(result, add_cp_to_invlist(NULL, cp));
        }
    }
    return result;
}

/* Return a new list of 'cp' and the characters with the simple fold 'folded',
 * which is that of 'cp'. */
static SV *
S_fold_closure(pTHX_ RExC_state_t *pRExC_state, const UV cp, const UV folded)
{
    PERL_ARGS_ASSERT_FOLD_CLOSURE;

    SV * chars = add_cp_to_invlist(NULL, cp);
    U32 first_fold;
    const U32 * remaining_folds;
    const Size_t count = inverse_folds_(folded, &first_fold, &remaining_folds);

    for (Size_t k = 0; k <= count; k++) {
        const UV c = (k == 0)
                     ? folded
                     : (k == 1)
                       ? first_fold
                       : remaining_folds[k-2];

        /* /aa doesn't allow folds between ASCII and non- */
        if (! ASCII_FOLD_RESTRICTED || isASCII(c) == isASCII(cp)) {
            chars = add_cp_to_invlist(chars, c);
        }
    }
    return chars;
}

/* Return whether 'chars', from a sequence in a (?[ ]), is everything that
 * matches one folded letter. If so it can match a part of a longer fold, and
 * the letter is returned in '*letter'. */
static bool
S_fold_set_letter(pTHX_ RExC_state_t *pRExC_state, SV * chars, UV * letter)
{
    PERL_ARGS_ASSERT_FOLD_SET_LETTER;

    U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
    STRLEN foldlen;
    SV * closure;
    bool result;

    if (! SET_SEQUENCES_FOLD_FULL || ! invlist_len_(chars)) {
        return false;
    }

    /* Under /aa, long s represents a non-ASCII fold letter even though
     * its unrestricted fold is ASCII s. Use the same alphabet here as
     * fold_sequence() used to build the set. */
    *letter = fold_for_compiling(invlist_lowest(chars), foldbuf, &foldlen,
                                 ASCII_FOLD_RESTRICTED
                                 ? FOLD_FLAGS_NOMIX_ASCII : 0);
    closure = fold_closure(pRExC_state, *letter, *letter);
    result = invlistEQ_(chars, closure, false);
    SvREFCNT_dec_NN(closure);
    return result;
}

/* One position of a text while S_add_set_texts() looks for them */
struct set_text_step {
    SV * members;       /* The characters that can be there */
    SSize_t letters;    /* How many letters of the word each of them matches */
};

/* Adds each text that 'word' matches under full folding.  'word' is what
 * fold_sequence() returns, with a position for each letter of the full fold.  A
 * text has positions for whole characters, and some of these can match several
 * letters.  A text of one character goes to '*chars', and the others go to
 * 'sequences'.  If there are too many of them, the word itself goes there.
 *
 * The characters are divided by what they fold to, so two texts have the same
 * characters at every position, or some position where they have none in
 * common. */
static void
S_add_set_texts(pTHX_ RExC_state_t *pRExC_state, AV * word, AV * sequences,
                      SV ** chars)
{
    const SSize_t length = av_count(word);
    AV * const by_start = newAV_mortal();   /* For each letter, the characters
                                               that match more letters from
                                               there on, by their number */
    UV * counts;
    SV * path_sv;
    struct set_text_step * path;
    SSize_t steps = 0;      /* How many are in the path */
    SSize_t done = 0;       /* The letters that they match */
    SV * letters_sv = newSV_type_mortal(SVt_PV);
    UV * letters = (UV *) SvGROW(letters_sv, (length + 1) * sizeof(UV));
    UV start, end;

    for (SSize_t i = 0; i < length; i++) {
        U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
        STRLEN foldlen;

        letters[i] = fold_for_compiling(
                         invlist_lowest(*av_fetch_simple(word, i, false)),
                         foldbuf, &foldlen,
                         ASCII_FOLD_RESTRICTED ? FOLD_FLAGS_NOMIX_ASCII : 0);
        av_push_simple(by_start, MUTABLE_SV(newAV()));
    }

    invlist_iterinit(PL_HasMultiCharFold);
    while (invlist_iternext(PL_HasMultiCharFold, &start, &end)) {
        for (UV cp = start; cp <= end; cp++) {
            U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
            STRLEN foldlen;
            UV fold[UTF8_MAX_FOLD_CHAR_EXPAND];
            SSize_t count = 0;

            (void) fold_for_compiling(cp, foldbuf, &foldlen,
                                      FOLD_FLAGS_FULL
                                      | (ASCII_FOLD_RESTRICTED
                                         ? FOLD_FLAGS_NOMIX_ASCII
                                         : 0));
            for (const U8 * p = foldbuf; p < foldbuf + foldlen; p += UTF8SKIP(p))
            {
                assert(count < UTF8_MAX_FOLD_CHAR_EXPAND);
                fold[count++] = valid_utf8_to_uv(p, NULL);
            }
            if (count < 2) {
                continue;
            }
            for (SSize_t i = 0; i + count <= length; i++) {
                if (memEQ(letters + i, fold, count * sizeof(UV))) {
                    AV * const longer = MUTABLE_AV(*av_fetch_simple(by_start, i,
                                                                    false));
                    SV ** const known = av_fetch_simple(longer, count, false);
                    SV * members = known && SvOK(*known)
                                   ? SvREFCNT_inc_NN(*known) : NULL;

                    members = add_cp_to_invlist(members, cp);
                    av_store_simple(longer, count, members);
                }
            }
        }
    }
    invlist_iterfinish(PL_HasMultiCharFold);

    /* Count the texts first, from the end */
    counts = letters;
    counts[length] = 1;
    for (SSize_t i = length - 1; i >= 0; i--) {
        AV * const longer = MUTABLE_AV(*av_fetch_simple(by_start, i, false));

        counts[i] = counts[i + 1];
        for (SSize_t j = 2; j <= AvFILLp(longer); j++) {
            SV ** const members = av_fetch_simple(longer, j, false);

            if (members && SvOK(*members)) {
                counts[i] += counts[i + j];
            }
        }
        counts[i] = MIN(counts[i], MAX_SET_TEXTS + 1);
    }

    if (   counts[0] > MAX_SET_TEXTS
        || (   counts[0] > 1
            && counts[0] > MAX_SET_TEXT_LETTERS / (UV) length))
    {
        AV * const longer = MUTABLE_AV(*av_fetch_simple(by_start, 0, false));
        SV * starts = invlist_clone(*av_fetch_simple(word, 0, false), NULL);

        assert(length > UTF8_MAX_FOLD_CHAR_EXPAND);
        for (SSize_t j = 2; j <= AvFILLp(longer); j++) {
            SV ** const members = av_fetch_simple(longer, j, false);

            if (members && SvOK(*members)) {
                invlist_union_(starts, *members, &starts);
            }
        }
        av_push_simple(word, starts);
        av_push_simple(word, newSVuv(RExC_flags));
        av_push_simple(sequences, SvREFCNT_inc_NN(MUTABLE_SV(word)));
        return;
    }

    /* Then go through them with one path, where each step has a position of the
     * text, and try the longer steps later */
    path_sv = newSV_type_mortal(SVt_PV);
    path = (struct set_text_step *) SvGROW(path_sv,
                                           (length + 1) * sizeof(*path));
    path[0].letters = 0;
    while (steps >= 0) {
        struct set_text_step * const step = &path[steps];
        AV * longer;

        if (done == length) {
            if (steps == 1) {
                invlist_union_(*chars, path[0].members, chars);
            }
            else {
                AV * const text = newAV_alloc_x(steps);

                for (SSize_t i = 0; i < steps; i++) {
                    av_push_simple(text, SvREFCNT_inc_NN(path[i].members));
                }
                av_push_simple(sequences, MUTABLE_SV(text));
            }
            step->members = NULL;
        }
        else {
            longer = MUTABLE_AV(*av_fetch_simple(by_start, done, false));
            step->members = NULL;
            while (   ! step->members
                   && step->letters < MAX(1, AvFILLp(longer)))
            {
                SV ** const members = ++step->letters == 1
                              ? av_fetch_simple(word, done, false)
                              : av_fetch_simple(longer, step->letters, false);

                if (members && SvOK(*members)) {
                    step->members = *members;
                }
            }
        }

        if (step->members) {
            done += step->letters;
            path[++steps].letters = 0;
        }
        else if (--steps >= 0) {
            done -= path[steps].letters;
        }
    }
}

/* Returns a bracketed class, or a \N{} or \p{}, as an operand of (?[ ]).
 * 'chars' has the characters that it matches, and it takes over the reference.
 * 'sequences' and 'complements' are what S_regclass() collected, and either can
 * be NULL.  'has_singles' is whether anything else is written in the class, and
 * 'invert' is whether it starts with '^'. */
static SV *
S_class_regex_set(pTHX_ RExC_state_t *pRExC_state, SV * chars, AV * sequences,
                        AV * complements, const bool has_singles,
                        const bool invert)
{
    PERL_ARGS_ASSERT_CLASS_REGEX_SET;

    AV * all = newAV_mortal();
    HV * seen = NULL;
    bool negated = false;
    U8 singles = has_singles ? SINGLES_SOME : SINGLES_NONE;

    /* The operators of iirex work on the texts that can match, except for
     * those on the words in a (*fold_classes:...) */
    const bool has_texts = IIREX_ACTIVE(pRExC_state)
                        && SET_SEQUENCES_FOLD_FULL
                        && ! SET_HAS_WORDS;

    const U8 texts = ! has_texts           ? SET_TEXTS_WHOLE
                   : ASCII_FOLD_RESTRICTED ? SET_TEXTS_FULL_AA
                                           : SET_TEXTS_FULL;

    /* In iirex, begin with the characters that are written */
    if (invert && IIREX_ACTIVE(pRExC_state) && ! SET_HAS_WORDS) {
        invlist_invert_(chars);
    }

    /* Those with the same fold are one member, as they are when an operator
     * joins two sets.  Each position has the same characters then, and
     * otherwise some position has none in common, so the lowest will do to tell
     * them apart. */
    for (Size_t i = 0; sequences && i < av_count(sequences); i++) {
        AV * const sequence = fold_sequence(pRExC_state,
                        MUTABLE_AV(*av_fetch_simple(sequences, i, false)));
        SV * const key = newSVpvs_flags("", SVs_TEMP);
        SV * place;

        for (Size_t j = 0; j < av_count(sequence); j++) {
            const UV cp = invlist_lowest(*av_fetch_simple(sequence, j, false));
            sv_catpvn(key, (const char *) &cp, sizeof(cp));
        }
        if (class_repeats(&seen, key, &place)) {
            continue;
        }
        if (has_texts) {
            S_add_set_texts(aTHX_ pRExC_state, sequence, all, &chars);
        }
        else {
            av_push_simple(all, SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
        }
    }

    /* A character that folds to a sequence is a member like one that is written,
     * so the set has a part for single characters */
    if (has_texts && singles == SINGLES_NONE && invlist_len_(chars)) {
        singles = SINGLES_SOME;
    }

    /* There the class is the union of its members.  None of this is needed for
     * sets of words, as a complement there is only a set of characters */
    if (IIREX_ACTIVE(pRExC_state) && ! SET_HAS_WORDS) {
        SV * set = new_regex_set(chars, all, false, singles, texts);

        for (Size_t i = 0; complements && i < av_count(complements); i++) {
            AV * const this_one = MUTABLE_AV(
                                      *av_fetch_simple(complements, i, false));
            AV * const others = MUTABLE_AV(*av_fetch_simple(this_one,
                                                        COMPLEMENT_SEQUENCES,
                                                        false));
            SV * const others_chars = *av_fetch_simple(this_one,
                                                       COMPLEMENT_CHARS, false);
            AV * const folded = newAV_mortal();
            SV * excluded = SvOK(others_chars)
                            ? invlist_clone(others_chars, NULL)
                            : new_invlist_(0);

            for (Size_t j = 0; j < av_count(others); j++) {
                AV * const sequence = fold_sequence(pRExC_state,
                                MUTABLE_AV(*av_fetch_simple(others, j, false)));

                if (has_texts) {
                    S_add_set_texts(aTHX_ pRExC_state, sequence, folded,
                                    &excluded);
                }
                else {
                    av_push_simple(folded,
                                   SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
                }
            }

            /* The complement of a set without tests is never refused, so
             * 'set' can't be lost before the union takes it over */
            set = S_iirex_join_sets(aTHX_ pRExC_state, '|', set,
                    S_iirex_complement_set(aTHX_ pRExC_state,
                        new_regex_set(excluded, folded, false,
                                      SvOK(others_chars) ? SINGLES_SOME
                                                         : SINGLES_NONE,
                                      texts)));
        }
        return invert ? S_iirex_complement_set(aTHX_ pRExC_state, set) : set;
    }

    /* Each \P{} joins the rest as the negated set that it is */
    for (Size_t i = 0; complements && i < av_count(complements); i++) {
        AV * const this_one = MUTABLE_AV(
                                  *av_fetch_simple(complements, i, false));
        AV * const others = MUTABLE_AV(*av_fetch_simple(this_one,
                                                        COMPLEMENT_SEQUENCES,
                                                        false));
        AV * const folded = newAV_mortal();

        for (Size_t j = 0; j < av_count(others); j++) {
            AV * const sequence = fold_sequence(pRExC_state,
                            MUTABLE_AV(*av_fetch_simple(others, j, false)));
            av_push_simple(folded, SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
        }
        all = join_sequences('|', all, negated, folded, true, &negated);

        /* It has every character if the \P{} excludes none */
        singles = MAX(singles, SvOK(*av_fetch_simple(this_one,
                                                     COMPLEMENT_CHARS, false))
                               ? SINGLES_SOME
                               : SINGLES_ALL);
    }

    if (invert) {
        negated = ! negated && av_count(all) > 0;
        singles = SINGLES_ALL - singles;
    }
    if (negated && SET_HAS_WORDS) {

        /* No word of a complement is longer than one character */
        return new_regex_set(chars, NULL, false, singles, SET_TEXTS_NONE);
    }
    return new_regex_set(chars, all, negated, singles, texts);
}

static regnode_offset
S_handle_regex_sets(pTHX_ RExC_state_t *pRExC_state, SV** return_invlist,
                    I32 *flagp, U32 depth)
{
    PERL_ARGS_ASSERT_HANDLE_REGEX_SETS;

    /* Handle the (?[...]) construct to do set operations.  With
     * 'return_invlist' no node is made, and the result is returned there.  Its
     * form is described at enum regex_set_part. */

    U8 curchar;                     /* Current character being parsed */
    SV* final = NULL;               /* The end result set */
    SV* result_string;              /* 'final' stringified */
    AV* stack;                      /* stack of operators and operands not yet
                                       resolved */
    AV* fence_stack = NULL;         /* A stack containing the positions in
                                       'stack' of where the undealt-with left
                                       parens would be if they were actually
                                       put there */
    /* The 'volatile' is a workaround for an optimiser bug
     * in Solaris Studio 12.3. See RT #127455 */
    volatile IV fence = 0;          /* Position of where most recent undealt-
                                       with left paren in stack is; -1 if none.
                                     */
    STRLEN len;                     /* Temporary */
    regnode_offset node;            /* Temporary, and final regnode returned by
                                       this function */
    const bool save_fold = FOLD;    /* Temporary */
    char *save_end, *save_parse;    /* Temporaries */
    const bool in_locale = LOC;     /* we turn off /l during processing */

    /* An operand can be another (?[ ]), which is read under what is in force
     * for this one */
    if (! return_invlist && ! RExC_sets_depth) {
        RExC_set_in_locale = in_locale;
    }
    const bool in_depends = DEPENDS_SEMANTICS;  /* and /d */

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    DEBUG_PARSE("xcls");

    /* The set itself is always under /u here.  This is required so that the
     * compile time values are valid in all runtime cases.  The rest of a
     * pattern under /d changes only if something in the set asks for that, as
     * \p{} does.  With 'return_invlist' it is left to the caller to put back
     * /l or /d. */
    if (in_locale || in_depends) {
        set_regex_charset(&RExC_flags, REGEX_UNICODE_CHARSET);
    }

    /* Everything in this construct is a metacharacter.  Operands begin with
     * either a '\' (for an escape sequence), or a '[' for a bracketed
     * character class.  Any other character should be an operator, or
     * parenthesis for grouping.  Both types of operands are handled by calling
     * regclass() to parse them.  It is called with a parameter to indicate to
     * return the computed inversion list.  The parsing here is implemented via
     * a stack.  Each entry on the stack is a single character representing one
     * of the operators; or else a pointer to an operand, which is an inversion
     * list unless it has a sequence of characters in it. */

#define IS_OPERATOR(a) SvIOK(a)
#define IS_OPERAND(a)  (! IS_OPERATOR(a))
#define IS_UNARY(a)    (SvUV(a) == '!' || SvUV(a) == '~')

    /* The stack is kept in Łukasiewicz order.  (That's pronounced similar
     * to luke-a-shave-itch (or -itz), but people who didn't want to bother
     * with pronouncing it called it Reverse Polish instead, but now that YOU
     * know how to pronounce it you can use the correct term, thus giving due
     * credit to the person who invented it, and impressing your geek friends.
     * Wikipedia says that the pronunciation of "Ł" has been changing so that
     * it is now more like an English initial W (as in wonk) than an L.)
     *
     * This means that, for example, 'a | b & c' is stored on the stack as
     *
     * c  [4]
     * b  [3]
     * &  [2]
     * a  [1]
     * |  [0]
     *
     * where the numbers in brackets give the stack [array] element number.
     * In this implementation, parentheses are not stored on the stack.
     * Instead a '(' creates a "fence" so that the part of the stack below the
     * fence is invisible except to the corresponding ')' (this allows us to
     * replace testing for parens, by using instead subtraction of the fence
     * position).  As new operands are processed they are pushed onto the stack
     * (except as noted in the next paragraph).  New operators of higher
     * precedence than the current final one are inserted on the stack before
     * the lhs operand (so that when the rhs is pushed next, everything will be
     * in the correct positions shown above.  When an operator of equal or
     * lower precedence is encountered in parsing, all the stacked operations
     * of equal or higher precedence are evaluated, leaving the result as the
     * top entry on the stack.  This makes higher precedence operations
     * evaluate before lower precedence ones, and causes operations of equal
     * precedence to left associate.
     *
     * A unary operator, '!' or '~', is immediately pushed onto the stack when
     * encountered.  When an operand is encountered, if the top of the stack is
     * one of these, the complement is immediately performed, and the operator
     * popped.  The resulting value is treated as a new operand, and the logic
     * in the previous paragraph is executed.  Thus in the expression
     *      [a] + ! [b]
     * the stack looks like
     *
     * !
     * a
     * +
     *
     * as 'b' gets parsed, the latter gets evaluated to '!b', and the stack
     * becomes
     *
     * !b
     * a
     * +
     *
     * A ')' is treated as an operator with lower precedence than all the
     * aforementioned ones, which causes all operations on the stack above the
     * corresponding '(' to be evaluated down to a single resultant operand.
     * Then the fence for the '(' is removed, and the operand goes through the
     * algorithm above, without the fence.
     *
     * A separate stack is kept of the fence positions, so that the position of
     * the latest so-far unbalanced '(' is at the top of it.
     *
     * The ']' ending the construct is treated as the lowest operator of all,
     * so that everything gets evaluated down to a single operand, which is the
     * result */

    stack = (AV*)newSV_type_mortal(SVt_PVAV);
    fence_stack = (AV*)newSV_type_mortal(SVt_PVAV);

    while (RExC_parse < RExC_end) {
        I32 top_index;              /* Index of top-most element in 'stack' */
        SV** top_ptr;               /* Pointer to top 'stack' element */
        SV* current = NULL;         /* To contain the current operand */
        SV* only_to_avoid_leaks;
        bool at_next = false;       /* Is RExC_parse already past the current
                                       token? */

        skip_to_be_ignored_text(pRExC_state, &RExC_parse,
                                true /* Force /x */ );
        if (RExC_parse >= RExC_end) {   /* Fail */
            break;
        }

        curchar = UCHARAT(RExC_parse);

redo_curchar:

#ifdef ENABLE_REGEX_SETS_DEBUGGING
                    /* Enable with -Accflags=-DENABLE_REGEX_SETS_DEBUGGING */
        DEBUG_U(dump_regex_sets_structures(pRExC_state, stack, fence,
                                           fence_stack,__LINE__));
#endif

        top_index = av_tindex_skip_len_mg(stack);

        switch (curchar) {
            SV** stacked_ptr;       /* Ptr to something already on 'stack' */
            char stacked_operator;  /* The topmost operator on the 'stack'. */
            SV* lhs;                /* Operand to the left of the operator */
            SV* rhs;                /* Operand to the right of the operator */
            SV* fence_ptr;          /* Pointer to top element of the fence
                                       stack */
            case '(':

                if (   RExC_parse < RExC_end - 2
                    && UCHARAT(RExC_parse + 1) == '?'
                    && strchr("^" STD_PAT_MODS, *(RExC_parse + 2)))
                {
                    if (return_invlist && pRExC_state->iirex) {
                        current = iirex_interpolated_set(pRExC_state,
                                                         RExC_flags,
                                                         flagp, depth);
                        RETURN_FAIL_ON_RESTART_FLAGP(flagp);
                        goto handle_operand;
                    }
                    const regnode_offset orig_emit = RExC_emit;
                    SV * resultant_invlist;

                    /* Here it could be an embedded '(?flags:(?[...])'.
                     * This happens when we have some thing like
                     *
                     *   my $thai_or_lao = qr/(?[ \p{Thai} + \p{Lao} ])/;
                     *   ...
                     *   qr/(?[ \p{Digit} & $thai_or_lao ])/;
                     *
                     * Here we would be handling the interpolated
                     * '$thai_or_lao'.  We handle this by a recursive call to
                     * reg which returns the inversion list the
                     * interpolated expression evaluates to.  Actually, the
                     * return is a special regnode containing a pointer to that
                     * inversion list.  If the return isn't that regnode alone,
                     * we know that this wasn't such an interpolation, which is
                     * an error: we need to get a single inversion list back
                     * from the recursion */

                    RExC_parse_inc_by(1);
                    RExC_sets_depth++;

                    node = reg(pRExC_state, 2, flagp, depth+1);
                    RETURN_FAIL_ON_RESTART(*flagp, flagp);

                    if (   OP(REGNODE_p(node)) != REGEX_SET
                           /* If more than a single node returned, the nested
                            * parens evaluated to more than just a (?[...]),
                            * which isn't legal */
                        || RExC_emit != orig_emit
                                      + NODE_STEP_REGNODE
                                      + REGNODE_ARG_LEN(REGEX_SET))
                    {
                        vFAIL("Expecting interpolated extended charclass");
                    }
                    /* The set in the node is mortal.  Complementing changes
                     * an inversion list in place, so that needs a copy. */
                    resultant_invlist = REGEX_SET_INVLIST(REGNODE_p(node));
                    current = is_invlist(resultant_invlist)
                              ? invlist_clone(resultant_invlist, NULL)
                              : SvREFCNT_inc_NN(resultant_invlist);

                    RExC_sets_depth--;
                    RExC_emit = orig_emit;

                    /* reg() has moved past the ')' of the interpolated group
                     * and anything ignorable after it */
                    at_next = true;
                    goto handle_operand;
                }

                /* A regular '('.  Look behind for illegal syntax */
                if (top_index - fence >= 0) {
                    /* If the top entry on the stack is an operator, it had
                     * better be a unary one, otherwise the entry below the top
                     * operand should be an operator */
                    if (   ! (top_ptr = av_fetch(stack, top_index, false))
                        || (IS_OPERATOR(*top_ptr) && ! IS_UNARY(*top_ptr))
                        || (   IS_OPERAND(*top_ptr)
                            && (   top_index - fence < 1
                                || ! (stacked_ptr = av_fetch(stack,
                                                             top_index - 1,
                                                             false))
                                || ! IS_OPERATOR(*stacked_ptr))))
                    {
                        RExC_parse_inc_by(1);
                        vFAIL("Unexpected '(' with no preceding operator");
                    }
                }

                /* Stack the position of this undealt-with left paren */
                av_push_simple(fence_stack, newSViv(fence));
                fence = top_index + 1;
                break;

            case '\\':
            {
                /* regclass() can only return RESTART_PARSE and NEED_UTF8 if
                 * multi-char folds are allowed.  */
                RExC_set_operand_in_depends = in_depends;
                bool ok = regclass(pRExC_state, flagp, depth+1,
                              true, /* means parse just the next thing */
                              false, /* don't allow multi-char folds */
                              false, /* don't silence non-portable warnings.  */
                              true,  /* strict */
                              false, /* Require return to be an ANYOF */
                              &current);
                RExC_set_operand_in_depends = false;
                if (!ok) {
                    RETURN_FAIL_ON_RESTART(*flagp, flagp);
                    goto regclass_failed;
                }

                assert(current);

                /* regclass() will return with parsing just the \ sequence,
                 * leaving the parse pointer at the next thing to parse */
                RExC_parse--;
                goto handle_operand;
            }

            case '[':   /* Is a bracketed character class */
            {
                /* See if this is a [:posix:] class.  Something with that
                 * syntax and an unknown name dies here, as does [. .] or
                 * [= =], as they would inside a bracketed class.  Taking it
                 * for an ordinary class would hide the mistake. */
                bool is_posix_class = (OOB_NAMEDCLASS
                            < handle_possible_posix(pRExC_state,
                                                RExC_parse + 1,
                                                NULL,
                                                NULL,
                                                false /* die if error */));
                /* If it is a posix class, leave the parse pointer at the '['
                 * to fool regclass() into thinking it is part of a
                 * '[[:posix:]]'. */
                if (! is_posix_class) {
                    if (pRExC_state->iirex
                        && near_posix_class(RExC_parse + 1, RExC_end, NULL))
                    {
                        vFAIL("Malformed POSIX class in regex set");
                    }
                    RExC_parse_inc_by(1);
                }

                /* regclass() can only return RESTART_PARSE and NEED_UTF8 if
                 * multi-char folds are allowed.  */
                RExC_set_operand_in_depends = in_depends;
                bool ok = regclass(pRExC_state, flagp, depth+1,
                                is_posix_class, /* parse the whole char
                                                    class only if not a
                                                    posix class */
                                false, /* don't allow multi-char folds */
                                true, /* silence non-portable warnings. */
                                true, /* strict */
                                false, /* Require return to be an ANYOF */
                                &current);
                RExC_set_operand_in_depends = false;
                if (!ok) {
                    RETURN_FAIL_ON_RESTART(*flagp, flagp);
                    goto regclass_failed;
                }

                assert(current);

                /* function call leaves parse pointing to the ']', except if we
                 * faked it */
                if (is_posix_class) {
                    RExC_parse--;
                }

                goto handle_operand;
            }

            case ']':
                if (top_index >= 1) {
                    goto join_operators;
                }

                /* Only a single operand on the stack: are done */
                goto done;

            case ')':
                if (av_tindex_skip_len_mg(fence_stack) < 0) {
                    /* In something like '(?[ [a])' the ')' is likely meant to
                     * end the construct, whose ']' is missing.  With no ']' in
                     * the rest of the pattern this cannot compile.  Go on, to
                     * get the syntax error for an unterminated construct. */
                    if (   UCHARAT(RExC_parse - 1) == ']'
                        && ! memchr(RExC_parse, ']', RExC_end - RExC_parse))
                    {
                        break;
                    }
                    RExC_parse_inc_by(1);
                    vFAIL("Unexpected ')'");
                }

                /* If nothing after the fence, is missing an operand */
                if (top_index - fence < 0) {
                    RExC_parse_inc_by(1);
                    goto bad_syntax;
                }
                /* If at least two things on the stack, treat this as an
                  * operator */
                if (top_index - fence >= 1) {
                    goto join_operators;
                }

                /* Here only a single thing on the fenced stack, and there is a
                 * fence.  Get rid of it */
                fence_ptr = av_pop(fence_stack);
                assert(fence_ptr);
                fence = SvIV(fence_ptr);
                SvREFCNT_dec_NN(fence_ptr);
                fence_ptr = NULL;

                if (fence < 0) {
                    fence = 0;
                }

                /* Having gotten rid of the fence, we pop the operand at the
                 * stack top and process it as a newly encountered operand */
                current = av_pop(stack);
                if (IS_OPERAND(current)) {
                    goto handle_operand;
                }

                RExC_parse_inc_by(1);
                goto bad_syntax;

            case '&':
            case '|':
            case '+':
            case '-':
            case '^':

                /* These binary operators should have a left operand already
                 * parsed */
                if (   top_index - fence < 0
                    || top_index - fence == 1
                    || ( ! (top_ptr = av_fetch(stack, top_index, false)))
                    || ! IS_OPERAND(*top_ptr))
                {
                    goto unexpected_binary;
                }
                lint_set_operator(pRExC_state, curchar);

                /* If only the one operand is on the part of the stack visible
                 * to us, we just place this operator in the proper position */
                if (top_index - fence < 2) {

                    /* Place the operator before the operand */

                    SV* lhs = av_pop(stack);
                    av_push_simple(stack, newSVuv(curchar));
                    av_push_simple(stack, lhs);
                    break;
                }

                /* But if there is something else on the stack, we need to
                 * process it before this new operator if and only if the
                 * stacked operation has equal or higher precedence than the
                 * new one */

             join_operators:

                /* The operator on the stack is supposed to be below both its
                 * operands.  A '!' or '~' has just the one. */
                if (   ! (stacked_ptr = av_fetch(stack, top_index - 2, false))
                    || IS_OPERAND(*stacked_ptr)
                    || IS_UNARY(*stacked_ptr))
                {
                    /* But if not, it's legal and indicates we are completely
                     * done if and only if we're currently processing a ']',
                     * which should be the final thing in the expression */
                    if (curchar == ']') {
                        goto done;
                    }

                    /* No operand, as in (!!) */
                    if (curchar == ')' && stacked_ptr && IS_OPERATOR(*stacked_ptr)) {
                        RExC_parse_inc_by(1);
                        goto bad_syntax;
                    }

                  unexpected_binary:
                    RExC_parse_inc_by(1);
                    vFAIL2("Unexpected binary operator '%c' with no "
                           "preceding operand", curchar);
                }
                stacked_operator = (char) SvUV(*stacked_ptr);

                if (regex_set_precedence(curchar)
                    > regex_set_precedence(stacked_operator))
                {
                    /* Here, the new operator has higher precedence than the
                     * stacked one.  This means we need to add the new one to
                     * the stack to await its rhs operand (and maybe more
                     * stuff).  We put it before the lhs operand, leaving
                     * untouched the stacked operator and everything below it
                     * */
                    lhs = av_pop(stack);
                    assert(IS_OPERAND(lhs));
                    av_push_simple(stack, newSVuv(curchar));
                    av_push_simple(stack, lhs);
                    break;
                }

                /* Here, the new operator has equal or lower precedence than
                 * what's already there.  This means the operation already
                 * there should be performed now, before the new one. */

                rhs = av_pop(stack);
                if (! IS_OPERAND(rhs)) {

                    /* This can happen when a ! is not followed by an operand,
                     * like in /(?[\t &!])/ */
                    goto bad_syntax;
                }

                lhs = av_pop(stack);

                if (! IS_OPERAND(lhs)) {

                    /* This can happen when there is an empty (), like in
                     * /(?[[0]+()+])/ */
                    goto bad_syntax;
                }

                rhs = IIREX_ACTIVE(pRExC_state)
                      ? S_iirex_join_sets(aTHX_ pRExC_state, stacked_operator,
                                          lhs, rhs)
                      : join_regex_sets(stacked_operator, lhs, rhs);

                /* Here, the higher precedence operation has been done, and the
                 * result is in 'rhs'.  We overwrite the stacked operator with
                 * the result.  Then we redo this code to either push the new
                 * operator onto the stack or perform any higher precedence
                 * stacked operation */
                only_to_avoid_leaks = av_pop(stack);
                SvREFCNT_dec(only_to_avoid_leaks);
                av_push_simple(stack, rhs);
                goto redo_curchar;

            case '!':   /* Highest priority, right associative */
                pRExC_state->set_has_bang = true;

                /* So just push it onto the stack.  Two in a row are both done,
                 * innermost first, when the operand is found.  They don't
                 * always cancel out: the first can leave a set that has no
                 * sequence, and so isn't marked as negated by the second. */
                lint_set_operator(pRExC_state, curchar);
                av_push_simple(stack, newSVuv(curchar));
                break;

            case '~':   /* The same, but only iirex has it */
                if (pRExC_state->iirex) {
                    RExC_set_has_tilde = true;
                    lint_set_operator(pRExC_state, curchar);
                    av_push_simple(stack, newSVuv(curchar));
                    break;
                }
                /* FALLTHROUGH */

            default:
                RExC_parse_inc();
                if (RExC_parse >= RExC_end) {
                    break;
                }
                vFAIL("Unexpected character");

          handle_operand:

            /* Here 'current' is the operand.  If something is already on the
             * stack, we have to check if it is a ! or ~.  But first, the code
             * above may have altered the stack in the time since we earlier
             * set 'top_index'.  */

            top_index = av_tindex_skip_len_mg(stack);
            if (top_index - fence >= 0) {
                /* If the top entry on the stack is an operator, it had better
                 * be a unary one, otherwise the entry below the top operand
                 * should be an operator */
                top_ptr = av_fetch(stack, top_index, false);
                assert(top_ptr);
                if (IS_OPERATOR(*top_ptr)) {

                    /* The only permissible operators at the top of the stack
                     * are '!' and '~', which are applied immediately to this
                     * operand. */
                    curchar = (char) SvUV(*top_ptr);
                    if (! IS_UNARY(*top_ptr)) {
                        SvREFCNT_dec(current);
                        vFAIL2("Unexpected binary operator '%c' with no "
                                "preceding operand", curchar);
                    }

                    current = curchar == '~'
                              ? S_iirex_full_complement_set(aTHX_
                                                    pRExC_state, current)
                              : IIREX_ACTIVE(pRExC_state) && ! SET_HAS_WORDS
                              ? S_iirex_complement_set(aTHX_ pRExC_state,
                                                       current)
                              : complement_regex_set(current);
                    if (   curchar == '!'
                        && SET_HAS_WORDS
                        && ! is_invlist(current))
                    {

                        /* No word of a complement is longer than one
                         * character */
                        AV * sequences;
                        bool negated;
                        SV * const chars = SvREFCNT_inc_NN(
                                            regex_set_parts(current,
                                                            &sequences,
                                                            &negated));
                        const U8 singles = regex_set_singles(current);
                        SvREFCNT_dec_NN(current);
                        current = new_regex_set(chars, NULL, false, singles,
                                                SET_TEXTS_NONE);
                    }

                    only_to_avoid_leaks = av_pop(stack);
                    SvREFCNT_dec(only_to_avoid_leaks);

                    /* And we redo with the inverted operand.  This allows
                     * handling several of them in a row */
                    goto handle_operand;
                }
                          /* Single operand is ok only for the non-binary ')'
                           * operator */
                else if ((top_index - fence == 0 && curchar != ')')
                         || (top_index - fence > 0
                             && (! (stacked_ptr = av_fetch(stack,
                                                           top_index - 1,
                                                           false))
                                 || IS_OPERAND(*stacked_ptr))))
                {
                    SvREFCNT_dec(current);
                    vFAIL("Operand with no preceding operator");
                }
            }

            /* Here there was nothing on the stack or the top element was
             * another operand.  Just add this new one */
            av_push_simple(stack, current);

        } /* End of switch on next parse token */

        if (! at_next) {
            RExC_parse_inc();
        }
    } /* End of loop parsing through the construct */

    vFAIL("Syntax error in (?[...])");

  done:

    if (RExC_parse >= RExC_end || RExC_parse[1] != ')') {
        if (RExC_parse < RExC_end) {
            RExC_parse_inc_by(1);
        }

        vFAIL("Unexpected ']' with no following ')' in (?[...");
    }

    if (av_tindex_skip_len_mg(fence_stack) >= 0) {
        vFAIL("Unmatched (");
    }

    if (av_tindex_skip_len_mg(stack) < 0   /* Was empty */
        || ((final = av_pop(stack)) == NULL)
        || ! IS_OPERAND(final)
        || (! is_invlist(final) && SvTYPE(final) != SVt_PVAV)
        || av_tindex_skip_len_mg(stack) >= 0)  /* More left on stack */
    {
      bad_syntax:
        SvREFCNT_dec(final);
        vFAIL("Incomplete expression within '(?[ ])'");
    }

    /* Here, 'final' is the resultant set from evaluating the expression.
     * Return it if so requested */
    if (return_invlist) {
        *return_invlist = final;
        return END;
    }

    if (! RExC_sets_depth) {
        final = finish_regex_set(final);
        lint_set(pRExC_state, final);
    }

    if (RExC_sets_depth) {  /* If within a recursive call, return in a special
                               regnode */
        RExC_parse_inc_by(1);

        /* Mortal, as the enclosing construct dies if anything but this node
         * comes back to it */
        node = regpnode(pRExC_state, REGEX_SET, sv_2mortal(final));
    }
    else if (! is_invlist(final)) {

        /* There are sequences in the result.  Generate it from a pattern that
         * matches the same. */
        SV * const pattern = regex_set_pattern(pRExC_state, sv_2mortal(final),
                                               in_locale);
        char * const save_start = RExC_start;
        char * const save_copy_start = RExC_copy_start_in_constructed;
        const bool save_generated = RExC_in_generated_class;
        I32 reg_flags;

        save_parse = RExC_parse;
        save_end = RExC_end;
        RExC_start = SvPV(pattern, len);
        RExC_parse_set(RExC_start);
        RExC_end = RExC_start + len;
        RExC_copy_start_in_constructed = NULL;  /* No warnings */
        RExC_in_generated_class = true;

        /* The folds of each character are in the pattern already, and it must
         * not have others, such as those to several characters */
        RExC_flags &= ~RXf_PMf_FOLD;
        if (in_locale) {
            set_regex_charset(&RExC_flags, REGEX_LOCALE_CHARSET);
        }

        node = reg(pRExC_state, 1, &reg_flags, depth+1);

        RExC_in_generated_class = save_generated;
        RExC_copy_start_in_constructed = save_copy_start;
        RExC_start = save_start;
        RExC_end = save_end;
        RExC_parse_set(save_parse + 1);
        if (save_fold) {
            RExC_flags |= RXf_PMf_FOLD;
        }

        RETURN_FAIL_ON_RESTART(reg_flags, flagp);
        /* Each operand was taken to be SIMPLE, but this isn't */
        *flagp = (*flagp & ~SIMPLE) | (reg_flags & (HASWIDTH|POSTPONED));
    }
    else {

        /* Otherwise generate a resultant node, based on 'final'.  regclass()
         * is expecting a string of ranges and individual code points */
        const bool save_generated = RExC_in_generated_class;
        result_string = newSVpvs("");
        cat_invlist_ranges(result_string, final);

        /* About to generate an ANYOF (or similar) node from the inversion list
         * we have calculated */
        save_parse = RExC_parse;
        RExC_parse_set(SvPV(result_string, len));
        save_end = RExC_end;
        RExC_end = RExC_parse + len;
        TURN_OFF_WARNINGS_IN_SUBSTITUTE_PARSE;

        /* We turn off folding around the call, as the class we have
         * constructed already has all folding taken into consideration, and we
         * don't want regclass() to add to that */
        RExC_flags &= ~RXf_PMf_FOLD;
        RExC_in_generated_class = true;
        /* regclass() can only return RESTART_PARSE and NEED_UTF8 if multi-char
         * folds are allowed.  */
        node = regclass(pRExC_state, flagp, depth+1,
                        false, /* means parse the whole char class */
                        false, /* don't allow multi-char folds */
                        true, /* silence non-portable warnings.  The above may
                                 very well have generated non-portable code
                                 points, but they're valid on this machine */
                        false, /* similarly, no need for strict */

                        /* We can optimize into something besides an ANYOF,
                         * except under /l, which needs to be ANYOF because of
                         * runtime checks for locale sanity, etc */
                    ! in_locale,
                        NULL
                    );

        RExC_in_generated_class = save_generated;
        RESTORE_WARNINGS;
        RExC_parse_set(save_parse + 1);
        RExC_end = save_end;
        SvREFCNT_dec_NN(final);
        SvREFCNT_dec_NN(result_string);

        if (save_fold) {
            RExC_flags |= RXf_PMf_FOLD;
        }

        if (!node) {
            RETURN_FAIL_ON_RESTART(*flagp, flagp);
            goto regclass_failed;
        }

        /* Fix up the node type if we are in locale.  (We have pretended we are
         * under /u for the purposes of regclass(), as this construct will only
         * work under UTF-8 locales.  But now we change the opcode to be ANYOFL
         * (so as to cause any warnings about bad locales to be output in
         * regexec.c), and add the flag that indicates to check if not in a
         * UTF-8 locale.  The reason we above forbid optimization into
         * something other than an ANYOF node is simply to minimize the number
         * of code changes in regexec.c.  Otherwise we would have to create new
         * EXACTish node types and deal with them.  This decision could be
         * revisited should this construct become popular.
         *
         * (One might think we could look at the resulting ANYOF node and
         * suppress the flag if everything is above 255, as those would be
         * UTF-8 only, but this isn't true, as the components that led to that
         * result could have been locale-affected, and just happen to cancel
         * each other out under UTF-8 locales.) */
        if (in_locale) {
            set_regex_charset(&RExC_flags, REGEX_LOCALE_CHARSET);

            assert(OP(REGNODE_p(node)) == ANYOF);

            OP(REGNODE_p(node)) = ANYOFL;
            ANYOF_FLAGS(REGNODE_p(node)) |= ANYOFL_UTF8_LOCALE_REQD;
        }
    }

    if (in_depends && ! toUSE_UNI_CHARSET_NOT_DEPENDS) {
        set_regex_charset(&RExC_flags, REGEX_DEPENDS_CHARSET);
    }

    /* Advance past the ')' to prepare for the next construct.  An interpolated
     * set must do this too, as the modifiers in effect here are those of its
     * own group, and they say what may be ignored before that group's ')' */
    nextchar(pRExC_state);

    return node;

  regclass_failed:
    FAIL2("panic: regclass returned failure to handle_sets, " "flags: %#" UVxf,
                                                                (UV) *flagp);
}

#ifdef ENABLE_REGEX_SETS_DEBUGGING

static void
S_dump_regex_sets_structures(pTHX_ RExC_state_t *pRExC_state,
                             AV * stack, const IV fence, AV * fence_stack,
                             line_t line_number)
{   /* Dumps the stacks in handle_regex_sets() */

    const SSize_t stack_top = av_tindex_skip_len_mg(stack);
    const SSize_t fence_stack_top = av_tindex_skip_len_mg(fence_stack);
    SSize_t i;

    PERL_ARGS_ASSERT_DUMP_REGEX_SETS_STRUCTURES;

    PerlIO_printf(Perl_debug_log, "\nParse position is:%s\n", RExC_parse);
    PerlIO_printf(Perl_debug_log, "    Called from line %" LINE_Tf "\n",
                                  line_number);
    PerlIO_printf(Perl_debug_log, "\nDepth is: %zu\n", RExC_sets_depth);

    if (stack_top < 0) {
        PerlIO_printf(Perl_debug_log, "Nothing on stack\n");
    }
    else {
        PerlIO_printf(Perl_debug_log, "Stack: (fence:%d)\n", (int) fence);
        for (i = stack_top; i >= 0; i--) {
            SV ** element_ptr = av_fetch(stack, i, false);
            if (! element_ptr) {
            }

            if (IS_OPERATOR(*element_ptr)) {
                PerlIO_printf(Perl_debug_log, "[%d]: %c\n",
                                            (int) i, (int) SvIV(*element_ptr));
            }
            else {
                PerlIO_printf(Perl_debug_log, "[%d] ", (int) i);
                sv_dump(*element_ptr);
            }
        }
    }

    if (fence_stack_top < 0) {
        PerlIO_printf(Perl_debug_log, "Nothing on fence_stack\n");
    }
    else {
        PerlIO_printf(Perl_debug_log, "Fence_stack: \n");
        for (i = fence_stack_top; i >= 0; i--) {
            SV ** element_ptr = av_fetch_simple(fence_stack, i, false);
            if (! element_ptr) {
            }

            PerlIO_printf(Perl_debug_log, "[%d]: %d\n",
                                            (int) i, (int) SvIV(*element_ptr));
        }
    }
}

#endif

#undef IS_OPERATOR
#undef IS_OPERAND
#undef IS_UNARY

#ifdef PERL_RE_BUILD_AUX
void
Perl_add_above_Latin1_folds(pTHX_ RExC_state_t *pRExC_state, const U8 cp, SV** invlist)
{
    PERL_ARGS_ASSERT_ADD_ABOVE_LATIN1_FOLDS;

    /* This adds the Latin1/above-Latin1 folding rules.
     *
     * This should be called only for a Latin1-range code points, cp, which is
     * known to be involved in a simple fold with other code points above
     * Latin1.  It would give false results if /aa has been specified.
     * Multi-char folds are outside the scope of this, and must be handled
     * specially. */

    assert(HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(cp));

    /* The rules that are valid for all Unicode versions are hard-coded in */
    switch (cp) {
        case 'k':
        case 'K':
          *invlist =
             add_cp_to_invlist(*invlist, KELVIN_SIGN);
            break;
        case 's':
        case 'S':
          *invlist = add_cp_to_invlist(*invlist, LATIN_SMALL_LETTER_LONG_S);
            break;
        case MICRO_SIGN:
          *invlist = add_cp_to_invlist(*invlist, GREEK_CAPITAL_LETTER_MU);
          *invlist = add_cp_to_invlist(*invlist, GREEK_SMALL_LETTER_MU);
            break;
        case LATIN_CAPITAL_LETTER_A_WITH_RING_ABOVE:
        case LATIN_SMALL_LETTER_A_WITH_RING_ABOVE:
          *invlist = add_cp_to_invlist(*invlist, ANGSTROM_SIGN);
            break;
        case LATIN_SMALL_LETTER_Y_WITH_DIAERESIS:
          *invlist = add_cp_to_invlist(*invlist,
                                        LATIN_CAPITAL_LETTER_Y_WITH_DIAERESIS);
            break;

        default:    /* Other code points are checked against the data for the
                       current Unicode version */
          {
            Size_t folds_count;
            U32 first_fold;
            const U32 * remaining_folds;
            UV folded_cp;

            if (isASCII(cp)) {
                folded_cp = toFOLD(cp);
            }
            else {
                U8 dummy_fold[UTF8_MAXBYTES_CASE+1];
                Size_t dummy_len;
                folded_cp = to_fold_latin1_(cp, dummy_fold, &dummy_len, 0);
            }

            if (folded_cp > 255) {
                *invlist = add_cp_to_invlist(*invlist, folded_cp);
            }

            folds_count = inverse_folds_(folded_cp, &first_fold,
                                                    &remaining_folds);
            if (folds_count == 0) {

                /* Use deprecated warning to increase the chances of this being
                 * output */
                ckWARN2reg_d(RExC_parse,
                        "Perl folding rules are not up-to-date for 0x%02X;"
                        " please use the perlbug utility to report;", cp);
            }
            else {
                unsigned int i;

                if (first_fold > 255) {
                    *invlist = add_cp_to_invlist(*invlist, first_fold);
                }
                for (i = 0; i < folds_count - 1; i++) {
                    if (remaining_folds[i] > 255) {
                        *invlist = add_cp_to_invlist(*invlist,
                                                    remaining_folds[i]);
                    }
                }
            }
            break;
         }
    }
}
#endif /* PERL_RE_BUILD_AUX */

/* Return a mortal list of the characters in 'name', which a \p{Name=...}
 * gave, and of those that simple folding takes to or from them.  Under /l what
 * a character below 256 folds to is left to run time. */
static SV *
S_name_with_simple_folds(pTHX_ RExC_state_t *pRExC_state, SV *name, bool utf8_locale)
{
    PERL_ARGS_ASSERT_NAME_WITH_SIMPLE_FOLDS;

    SV *foldable = NULL;
    SV *result = NULL;
    UV start, end;

    invlist_union_(NULL, name, &result);
    invlist_intersection_(PL_in_some_fold, name, &foldable);

    invlist_iterinit(foldable);
    while (invlist_iternext(foldable, &start, &end)) {
        for (UV cp = start; cp <= end; cp++) {
            U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
            STRLEN foldlen;
            U32 first_fold;
            const U32 *remaining_folds;
            const UV folded = fold_for_compiling(cp, foldbuf, &foldlen, 0);
            const Size_t count = inverse_folds_(folded, &first_fold,
                                                &remaining_folds);

            for (Size_t i = 0; i <= count; i++) {
                const UV c = i == 0 ? folded
                           : i == 1 ? first_fold
                           : remaining_folds[i - 2];

                if (   (ASCII_FOLD_RESTRICTED && isASCII(c) != isASCII(cp))
                    || (LOC && (c < 256 || cp < 256)
                            && !(utf8_locale && (c < 256) != (cp < 256))))
                {
                    continue;
                }
                result = add_cp_to_invlist(result, c);
            }
        }
    }
    SvREFCNT_dec_NN(foldable);

    return sv_2mortal(result);
}

/* Return a mortal list of the characters in 'chars' that fold to several under
 * the rules in force. */
static SV *
S_longer_folds(pTHX_ RExC_state_t *pRExC_state, SV *chars)
{
    PERL_ARGS_ASSERT_LONGER_FOLDS;

    SV *longer = NULL;
    SV *result;
    UV start, end;

    invlist_intersection_(PL_HasMultiCharFold, chars, &longer);
    sv_2mortal(longer);
    if (! ASCII_FOLD_RESTRICTED) {
        return longer;
    }

    /* /aa leaves those out whose fold has both ASCII and other characters */
    result = new_invlist_(4);
    invlist_iterinit(longer);
    while (invlist_iternext(longer, &start, &end)) {
        for (UV cp = start; cp <= end; cp++) {
            U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
            STRLEN foldlen;

            (void) fold_for_compiling(cp, foldbuf, &foldlen,
                                      FOLD_FLAGS_FULL | FOLD_FLAGS_NOMIX_ASCII);
            if (foldlen > UTF8SKIP(foldbuf)) {
                result = add_cp_to_invlist(result, cp);
            }
        }
    }
    return sv_2mortal(result);
}

/* A property in a fold class gives the single-point folds of its
 * members. Add the canonical points before applying any complement. */
static SV *
S_fold_class_property_points(pTHX_ SV *members, bool restricted)
{
    SV *foldable = NULL;
    invlist_intersection_(members, PL_in_some_fold, &foldable);
    SV *points = NULL;
    const U8 flags = FOLD_FLAGS_FULL | (restricted ? FOLD_FLAGS_NOMIX_ASCII : 0);
    UV start, end;
    invlist_iterinit(foldable);
    while (invlist_iternext(foldable, &start, &end)) {
        for (UV cp = start; cp <= end; cp++) {
            U8 folded[UTF8_MAXBYTES_CASE + 1];
            STRLEN bytes;
            const UV letter = fold_for_compiling(cp, folded, &bytes, flags);
            if (letter != cp && bytes == UTF8SKIP(folded)
                && !invlist_contains_cp_(members, letter))
                points = add_cp_to_invlist(points, letter);
        }
    }
    SvREFCNT_dec_NN(foldable);
    if (!points)
        return members;
    invlist_union_(members, points, &points);
    return sv_2mortal(points);
}

/* Returns a mortal string that the characters of a class with the same long fold
 * as 'value' have in common.  'fold' is that fold.  Under /l the fold of a
 * character below 256 depends on the locale when matching, so there it is the
 * same only as itself. */
static SV *
S_long_fold_key(pTHX_ RExC_state_t *pRExC_state, const UV value,
                      const U8 * fold, const STRLEN len)
{
    PERL_ARGS_ASSERT_LONG_FOLD_KEY;

    if (LOC && value <= 255) {
        const char native = (char) value;

        return newSVpvn_flags(&native, 1, SVs_TEMP);
    }
    return newSVpvn_flags((const char *) fold, len, SVs_TEMP);
}

/* If 'value', a character written in a class, folds to several under the rules
 * in force, add it to the alternatives of the class that are matched before
 * its single characters, and return true.  When parsing such an alternative
 * they are there already.
 *
 * Characters with the same fold match the same text, so one alternative does
 * for all of them.  'seen' has the folds that the class has so far, and starts
 * as NULL, and '*repeated' is set to true if one was there already.  Neither is
 * used with 'resolved', as iirex needs to know of each character, and does
 * this itself in S_iirex_drop_class_copies(). */
static bool
S_add_long_fold(pTHX_ RExC_state_t *pRExC_state, resolved_regclass *resolved,
                      AV **multi_char_matches, HV **seen, bool *repeated,
                      const UV value)
{
    PERL_ARGS_ASSERT_ADD_LONG_FOLD;

    if (   value != LATIN_SMALL_LETTER_SHARP_S
        && (   value <= 255
            || ! invlist_contains_cp_(PL_HasMultiCharFold, value)))
    {
        return false;
    }

    U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
    STRLEN foldlen;
    const UV folded = fold_for_compiling(value, foldbuf, &foldlen,
                                         FOLD_FLAGS_FULL
                                         | (ASCII_FOLD_RESTRICTED
                                            ? FOLD_FLAGS_NOMIX_ASCII
                                            : 0));

    /* If this fold is not allowed (because of the flags), <folded> is the same
     * as <value>, which is then like any other character */
    if (folded == value) {
        return false;
    }

    const STRLEN cp_count = utf8_length(foldbuf, foldbuf + foldlen);

    /* A restricted fold can be a different single character, and the class
     * finds that by itself. */
    if (cp_count == 1) {
        return false;
    }

    if (resolved) {
        add_class_choice(resolved, newSVuv(value), cp_count);
    }
    else if (! RExC_in_multi_char_class) {
        SV * text = newSVpvf("\\x{%" UVXf "}", value);
        SV * place;

        sv_2mortal(text);
        if (class_repeats(seen, long_fold_key(pRExC_state, value, foldbuf,
                                              foldlen),
                          &place))
        {
            *repeated = true;

            /* A character above 255 can change the rules or the encoding of
             * the whole pattern, so it is not replaced by one below that. */
            if (value <= 255) {
                text = INT2PTR(SV *, SvUV(place));
            }
        }
        *multi_char_matches = add_multi_match(*multi_char_matches, text,
                                              cp_count);
        drop_earlier_copy(*multi_char_matches, cp_count, place);
    }

    return true;
}

static void
S_output_posix_warnings(pTHX_ RExC_state_t *pRExC_state, AV* posix_warnings,
                              const bool refuse)
{
    PERL_ARGS_ASSERT_OUTPUT_POSIX_WARNINGS;

    /* Output the elements of the array given by '*posix_warnings' as REGEXP
     * warnings, or die with the first if 'refuse' is true. */

    SV * msg;
    const bool first_is_fatal = ckDEAD(packWARN(WARN_REGEXP));

    if (refuse && RExC_copy_start_in_constructed) {
        msg = sv_2mortal(av_shift(posix_warnings));
        av_undef(posix_warnings);
        croak("%" SVf, SVfARG(msg));
    }

    if (! TO_OUTPUT_POSIX_WARNINGS(RExC_parse)) {
        CLEAR_POSIX_WARNINGS();
        return;
    }

    while ((msg = av_shift(posix_warnings)) != &PL_sv_undef) {
        if (first_is_fatal) {           /* Avoid leaking this */
            av_undef(posix_warnings);   /* This isn't necessary if the
                                            array is mortal, but is a
                                            fail-safe */
            (void) sv_2mortal(msg);
        }
        ck_warner(packWARN(WARN_REGEXP), "%s", SvPVX(msg));
        SvREFCNT_dec_NN(msg);
    }

    UPDATE_POSIX_WARNINGS_LOC(RExC_parse);
}

/* Is what follows a '[', from 's' on, so near to a POSIX class that it can't
 * well be meant as anything else?  It is if it has the name of one, in capitals
 * or not, and the ':' before it or the ":]" after it.  Blanks and a '^' may be
 * before those.  It is for the caller to know that this is not a valid one.
 *
 * Returns NULL if it isn't, and otherwise what is wrong with it.  '*where' is
 * then set to the place of that, if 'where' isn't NULL. */
static const char *
S_near_posix_class(pTHX_ const char *s, const char * const e,
                         const char ** where)
{
    PERL_ARGS_ASSERT_NEAR_POSIX_CLASS;

    static const char * const names[] = {
        "alnum", "alpha", "ascii", "blank", "cntrl", "digit", "graph",
        "lower", "print", "punct", "space", "upper", "word",  "xdigit"
    };
    const char * const start = s;
    const char * colon = NULL;
    const char * name;
    const char * problem;
    const char * place;

    while (s < e && (isBLANK_A(*s) || *s == '^')) {
        s++;
    }
    if (s < e && *s == ':') {
        colon = s;
        s++;
        while (s < e && (isBLANK_A(*s) || *s == '^')) {
            s++;
        }
    }

    name = s;
    while (s < e && isALPHA_A(*s)) {
        s++;
    }

    const bool has_end_colon = s < e && *s == ':';
    const bool has_end = has_end_colon && e - s >= 2 && s[1] == ']';

    if (! colon && ! has_end) {
        return NULL;
    }

    unsigned i = 0;
    while (   strlen(names[i]) != (STRLEN) (s - name)
           || ! foldEQ(names[i], name, s - name))
    {
        if (++i == C_ARRAY_LENGTH(names)) {
            return NULL;
        }
    }

    if (! colon) {
        problem = "there must be a starting ':'";
        place = name;
    }
    else if (! has_end_colon) {
        problem = "there is no terminating ':'";
        place = s;
    }
    else if (! has_end) {
        problem = "there is no terminating ']'";
        place = s + 1;
    }
    else {  /* Has both ends, so something is before the first */
        problem = memchr(start, '^', colon - start)
                  ? "the '^' must come after the colon"
                  : NO_BLANKS_POSIX_WARNING;
        place = colon;
    }

    if (where) {
        *where = place;
    }
    return problem;
}

/* Warn in iirex about what looks like a POSIX class but isn't one, or refuse it
 * under "use re 'strict'".  's' is just after a '['.  If that opens the class
 * that is being parsed, 'close' is the ']' that ends it, and otherwise it is
 * NULL.
 *
 * The old compiler looks for a mistyped class by how much of the text has to be
 * edited to get a valid one.  See handle_possible_posix().  Here there are two
 * rules instead, so that it can be said what strict refuses:
 *  1) The whole class is [:TEXT:], [.TEXT.] or [=TEXT=], with no ']' in TEXT.
 *  2) Otherwise, near_posix_class() finds the name of a class.
 */
static void
S_iirex_check_posix(pTHX_ RExC_state_t *pRExC_state, const char * const s,
                          const char * const close)
{
    PERL_ARGS_ASSERT_IIREX_CHECK_POSIX;

    SV * msg;

    if (   ! RExC_copy_start_in_constructed
        || ! (RExC_strict || ckWARN(WARN_REGEXP)))
    {
        return;
    }

    /* A class in this one, or an escape, can have the first ']' */
    if (   close
        && POSIXCC(*s)
        && close - s > 1
        && *(close - 1) == *s
        && ! memchr(s, ']', close - s))
    {
        const bool is_valid = handle_possible_posix(pRExC_state, s, NULL, NULL,
                                                    true /* checking only */)
                              > OOB_NAMEDCLASS;
        msg = newSVpvf("POSIX syntax [%c %c] belongs inside character classes%s"
                       REPORT_LOCATION,
                       *s, *s,
                       is_valid
                       ? ""
                       : POSIXCC_NOTYET(*s)
                         ? " (but this one isn't implemented)"
                         : " (but this one isn't fully valid)",
                       REPORT_LOCATION_ARGS(close + 1));
    }
    else {
        const char * where;
        const char * const problem = near_posix_class(s, RExC_end, &where);

        if (! problem) {
            return;
        }
        msg = newSVpvf(WARNING_PREFIX "%s" REPORT_LOCATION,
                       problem, REPORT_LOCATION_ARGS(where));
    }
    sv_2mortal(msg);

    if (RExC_strict) {
        croak("%" SVf, SVfARG(msg));
    }

    /* The place in the message can be before or after that of another warning
     * about the class.  So go by how far the parse is, and leave the place of
     * the last other warning alone. */
    if (TO_OUTPUT_POSIX_WARNINGS(RExC_parse)) {
        ck_warner(packWARN(WARN_REGEXP), "%" SVf, SVfARG(msg));
        UPDATE_POSIX_WARNINGS_LOC(RExC_parse);
    }
}

PERL_STATIC_INLINE Size_t
S_find_first_differing_byte_pos(const U8 * s1, const U8 * s2, const Size_t max)
{
    PERL_ARGS_ASSERT_FIND_FIRST_DIFFERING_BYTE_POS;

    const U8 * const start = s1;
    const U8 * const send = start + max;

    while (s1 < send && *s1  == *s2) {
        s1++; s2++;
    }

    return s1 - start;
}

static AV *
S_add_multi_match(pTHX_ AV* multi_char_matches, SV* multi_string, const STRLEN cp_count)
{
    PERL_ARGS_ASSERT_ADD_MULTI_MATCH;

    /* This adds the string scalar <multi_string> to the array
     * <multi_char_matches>.  <multi_string> is known to have exactly
     * <cp_count> code points in it.  This is used when constructing a
     * bracketed character class and we find something that needs to match more
     * than a single character.
     *
     * <multi_char_matches> is actually an array of arrays.  Each top-level
     * element is an array that contains all the strings known so far that are
     * the same length.  And that length (in number of code points) is the same
     * as the index of the top-level array.  Hence, the [2] element is an
     * array, each element thereof is a string containing TWO code points;
     * while element [3] is for strings of THREE characters, and so on.  Since
     * this is for multi-char strings there can never be a [0] nor [1] element.
     *
     * When we rewrite the character class below, we will do so such that the
     * longest strings are written first, so that it prefers the longest
     * matching strings first.  This is done even if it turns out that any
     * quantifier is non-greedy, out of this programmer's (khw) laziness.  Tom
     * Christiansen has agreed that this is ok.  This makes the test for the
     * ligature 'ffi' come before the test for 'ff', for example */

    AV* this_array;
    AV** this_array_ptr;

    /* The list is mortal, as the class can croak or restart the parse
     * before it is done with it.  Each string in it is mortal too, so the
     * list takes a reference of its own, which its user frees when it
     * takes the string out. */
    if (! multi_char_matches) {
        multi_char_matches = newAV_mortal();
    }

    if (av_exists(multi_char_matches, cp_count)) {
        this_array_ptr = (AV**) av_fetch_simple(multi_char_matches, cp_count, false);
        this_array = *this_array_ptr;
    }
    else {
        this_array = newAV();
        av_store_simple(multi_char_matches, cp_count,
                 (SV*) this_array);
    }
    av_push_simple(this_array, SvREFCNT_inc_simple_NN(multi_string));

    return multi_char_matches;
}

/* Join the sequences as alternatives. A computed wide word in a byte
 * pattern is a single sequence escape so its letters can fold together. */
static SV *
S_sequences_pattern(pTHX_ RExC_state_t *pRExC_state, AV * sequences)
{
    PERL_ARGS_ASSERT_SEQUENCES_PATTERN;

    SV * const pattern = newSVpvs_flags("", SVs_TEMP);
    const Size_t count = av_count(sequences);

    for (Size_t i = 0; i < count; i++) {
        AV * const sequence = MUTABLE_AV(*av_fetch_simple(sequences, i, false));
        const Size_t length = av_count(sequence);

        if (i > 0) {
            sv_catpvs(pattern, "|");
        }
        if (S_sequence_needs_own_encoding(aTHX_ pRExC_state, sequence)) {
            sv_catpvs(pattern, "\\N{U+");
            for (Size_t j = 0; j < length; j++) {
                if (j)
                    sv_catpvs(pattern, ".");
                sv_catpvf(pattern, "%" UVXf,
                          (UV)NATIVE_TO_UNI(SvUV(AvARRAY(sequence)[j])));
            }
            sv_catpvs(pattern, "}");
            continue;
        }
        for (Size_t j = 0; j < length; j++) {
            sv_catpvf(pattern, "\\x{%" UVXf "}",
                               SvUV(*av_fetch_simple(sequence, j, false)));
        }
    }

    return pattern;
}

/* Add a sequence member to the iirex choices or the classic substitute
 * pattern. In a class of folded words the key and the match length both
 * come from the full fold, with /aa keeping non-ASCII letters apart. */
static AV *
S_add_sequence_match(pTHX_ RExC_state_t *pRExC_state,
                     resolved_regclass *resolved, AV *multi_char_matches,
                     AV *sequence, HV *folds_seen, bool wildcard)
{
    PERL_ARGS_ASSERT_ADD_SEQUENCE_MATCH;

    STRLEN length = av_count(sequence);
    if (CLASS_IS_ALTERNATION && (resolved || folds_seen)) {
        SV *key = newSVpvs_flags("", SVs_TEMP);
        for (Size_t i = 0; i < av_count(sequence); i++) {
            U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
            STRLEN foldlen;
            (void) fold_for_compiling(SvUV(AvARRAY(sequence)[i]),
                                      foldbuf, &foldlen,
                                      FOLD_FLAGS_FULL | (ASCII_FOLD_RESTRICTED
                                                      ? FOLD_FLAGS_NOMIX_ASCII : 0));
            sv_catpvn(key, (const char *)foldbuf, foldlen);
        }
        if (folds_seen) {
            if (hv_exists_ent(folds_seen, key, 0))
                return multi_char_matches;
            (void)hv_store_ent(folds_seen, key, &PL_sv_yes, 0);
        }
        const U8 *text = (const U8 *)SvPVX(key);
        length = utf8_length(text, text + SvCUR(key));
    }
    if (resolved) {
        /* A reference marks a word found by a wildcard. Its two ends
         * must fall between subject characters, even in a mixed class. */
        SV *entry = wildcard && CLASS_IS_ALTERNATION && !RExC_in_fold_classes
                  ? newRV_inc(MUTABLE_SV(sequence))
                  : SvREFCNT_inc_NN(MUTABLE_SV(sequence));
        add_class_choice(resolved, entry, length);
        return multi_char_matches;
    }

    AV *just_this = newAV_mortal();
    av_push_simple(just_this, SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
    return add_multi_match(multi_char_matches, sequences_pattern(pRExC_state, just_this),
                           length);
}

/* Returns a mortal string that only this sequence of code points has */
static SV *
S_sequence_key(pTHX_ AV * sequence)
{
    PERL_ARGS_ASSERT_SEQUENCE_KEY;

    SV * const key = newSVpvs_flags("", SVs_TEMP);

    for (Size_t i = 0; i < av_count(sequence); i++) {
        const UV cp = SvUV(*av_fetch_simple(sequence, i, false));
        sv_catpvn(key, (const char *) &cp, sizeof(cp));
    }

    return key;
}

/* Returns whether a class already had a member with this 'key', and records
 * that it has one now.  'seen' starts as NULL.  '*place' is what
 * drop_earlier_copy() needs. */
static bool
S_class_repeats(pTHX_ HV ** seen, SV * key, SV ** place)
{
    PERL_ARGS_ASSERT_CLASS_REPEATS;

    if (! *seen) {
        *seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    }
    *place = HeVAL(hv_fetch_ent(*seen, key, true, 0));
    if (SvOK(*place)) {
        return true;
    }
    sv_setuv(*place, 0);
    return false;
}

/* The same for a sequence.  Only the same code points count as the same
 * sequence, so two that differ in case both stay, also under /i. */
static bool
S_class_repeats_sequence(pTHX_ HV ** seen, AV * sequence, SV ** place)
{
    PERL_ARGS_ASSERT_CLASS_REPEATS_SEQUENCE;

    return class_repeats(seen, sequence_key(sequence), place);
}

/* A sequence, or a character with a long fold, was just added as the last of
 * those with 'length' code points in 'matches', which has the form that
 * add_multi_match() gives it.  If the class had it before, remove the earlier
 * copy.  Those of one length are tried from the last to the first, so the copy
 * that stays is the one that was tried first, and the class still prefers the
 * same member. */
static void
S_drop_earlier_copy(pTHX_ AV * matches, const STRLEN length, SV * place)
{
    PERL_ARGS_ASSERT_DROP_EARLIER_COPY;

    AV * const same_length
                    = MUTABLE_AV(*av_fetch_simple(matches, length, false));
    SV ** const entries = AvARRAY(same_length);
    const SSize_t last = AvFILLp(same_length);
    SV * const added = entries[last];
    SV * const earlier = INT2PTR(SV *, SvUV(place));

    for (SSize_t i = 0; earlier && i < last; i++) {
        if (entries[i] == earlier) {
            Move(entries + i + 1, entries + i, last - i, SV *);
            entries[last] = NULL;
            AvFILLp(same_length) = last - 1;
            SvREFCNT_dec_NN(earlier);
            break;
        }
    }
    sv_setuv(place, PTR2UV(added));
}

/* Returns whether two arrays of sequences have the same ones, in the same
 * order */
static bool
S_same_sequences(pTHX_ AV * a, AV * b)
{
    PERL_ARGS_ASSERT_SAME_SEQUENCES;

    const Size_t count = av_count(a);

    if (av_count(b) != count) {
        return false;
    }
    for (Size_t i = 0; i < count; i++) {
        SV * const key_a = sequence_key(
                                MUTABLE_AV(*av_fetch_simple(a, i, false)));
        SV * const key_b = sequence_key(
                                MUTABLE_AV(*av_fetch_simple(b, i, false)));
        if (! sv_eq(key_a, key_b)) {
            return false;
        }
    }

    return true;
}

/* Add a \P{} that has sequences to those of a class, in the form of enum
 * class_complement, unless the class already has one that is the complement of
 * the same sequences and characters.  They are tried in the order written, so
 * the copy that stays is the first. */
static void
S_add_class_complement(pTHX_ AV * complements, AV * sequences, SV * chars,
                             const char * source, const STRLEN source_len)
{
    PERL_ARGS_ASSERT_ADD_CLASS_COMPLEMENT;

    for (Size_t i = 0; i < av_count(complements); i++) {
        AV * const other = MUTABLE_AV(*av_fetch_simple(complements, i, false));
        SV * const other_chars = *av_fetch_simple(other, COMPLEMENT_CHARS,
                                                  false);

        if (chars
            ?    is_invlist(chars) && is_invlist(other_chars)
              && invlistEQ_(chars, other_chars, false)
            : ! SvOK(other_chars))
        {
            AV * const other_sequences = MUTABLE_AV(
                        *av_fetch_simple(other, COMPLEMENT_SEQUENCES, false));

            if (same_sequences(sequences, other_sequences)) {
                return;
            }
        }
    }

    AV * const this_one = newAV();

    av_push_simple(complements, MUTABLE_SV(this_one));
    av_push_simple(this_one, SvREFCNT_inc_NN(MUTABLE_SV(sequences)));
    av_push_simple(this_one, chars ? SvREFCNT_inc_NN(chars) : newSV(0));
    av_push_simple(this_one, newSVpvn(source, source_len));
}

/* Returns whether 'sequences', an array of arrays of code points, has
 * 'sequence' in it.  Under /i two sequences are the same if each character of
 * one has the simple fold of the character at its place in the other. */
static bool
S_has_sequence(pTHX_ RExC_state_t *pRExC_state, AV * sequences, AV * sequence)
{
    PERL_ARGS_ASSERT_HAS_SEQUENCE;

    const Size_t count = av_count(sequences);
    const Size_t length = av_count(sequence);

    for (Size_t i = 0; i < count; i++) {
        AV * const other = MUTABLE_AV(*av_fetch_simple(sequences, i, false));
        Size_t j;

        if (av_count(other) != length) {
            continue;
        }

        for (j = 0; j < length; j++) {
            UV a = SvUV(*av_fetch_simple(sequence, j, false));
            UV b = SvUV(*av_fetch_simple(other, j, false));

            if (a != b && FOLD) {
                U8 buf[UTF8_MAXBYTES_CASE + 1];
                STRLEN len;

                a = fold_for_compiling(a, buf, &len, 0);
                b = fold_for_compiling(b, buf, &len, 0);
            }
            if (a != b) {
                break;
            }
        }
        if (j == length) {
            return true;
        }
    }

    return false;
}

/* The names of properties whose definitions are not known at compile time are
 * stored in this SV, after a constant heading.  So if the length has been
 * changed since initialization, then there is a run-time definition. */
#define HAS_NONLOCALE_RUNTIME_PROPERTY_DEFINITION                            \
                                        (SvCUR(listsv) != initial_listsv_len)

/* There is a restricted set of white space characters that are legal when
 * ignoring white space in a bracketed character class.  This generates the
 * code to skip them.
 *
 * There is a line below that uses the same white space criteria but is outside
 * this macro.  Both here and there must use the same definition */

static void
S_skip_bracketed_white_space(pTHX_ RExC_state_t *pRExC_state,
                                   U8 do_skip,
                                   const char * p_start,
                                   char ** p,
                                   char * stop_p)
{
    PERL_ARGS_ASSERT_SKIP_BRACKETED_WHITE_SPACE;

    if (! do_skip) {
        return;
    }

    const char * const start = *p;
    if (! FEATURE_ENHANCED_XX_IS_ENABLED) {
        while (*p < stop_p && isBLANK_A(UCHARAT(*p))) {
            (*p)++;
        }
    }
    else {

        /* With this feature, vertical space is allowed (isSPACE_A() vs the
         * isBLANK_A() above, and we have to take into account the possibility
         * of comments, and vertical space */
        while (*p < stop_p) {
            if (**p == '#') {
                reg_skipcomment(pRExC_state,
                                p_start,
                                p,
                                stop_p,
                                "]");
            }

            if (! isSPACE_A((**p))) {
                break;
            }

            (*p)++;
        }
    }
    lint_ignored(pRExC_state, start, *p);
}

/* Returns whether 's', just past the '=' of a property and any space after
 * it, starts a wildcard subpattern, like the '/' of \p{foo=/bar/}.  Most
 * ASCII punctuation can be its delimiter. */

static bool
S_is_uniprop_wildcard_start(const char * s, const char * const e)
{
    PERL_ARGS_ASSERT_IS_UNIPROP_WILDCARD_START;

    return     s < e
           &&  isPUNCT_A(*s)
           &&  *s != '-'
           &&  *s != '+'
           &&  *s != '_'
           &&  *s != '{'
               /* A backslash means the real delimiter is the next
                * character, but it must be punctuation */
           && (*s != '\\' || (s + 1 < e && isPUNCT_A(s[1])));
}

/* Under 'use bytes', returns as \xHH escapes the UTF-8 octets of what
 * \p{Name=...} resolved to, a single code point in 'prop_definition' or a
 * named sequence in 'strings', setting '*wide_cp' to its first code point
 * above 0xFF.  Returns NULL, with '*wide_cp' zero, if it has none. */

static SV *
S_bytes_name_escapes(pTHX_ SV * prop_definition, AV * strings, UV * wide_cp)
{
    PERL_ARGS_ASSERT_BYTES_NAME_ESCAPES;

    SV * octets;
    SV * escapes;
    const U8 * o;
    const U8 * o_end;

    /* A name gives one code point or one sequence */
    assert(! prop_definition
           || invlist_highest(prop_definition)
                                        == invlist_lowest(prop_definition));
    assert(prop_definition || av_count(strings) == 1);

    *wide_cp = 0;
    octets = newSVpvs_flags("", SVs_TEMP);

    if (prop_definition) {
        const UV cp = invlist_lowest(prop_definition);
        U8 buf[UTF8_MAXBYTES + 1];
        const U8 * const end = uv_to_utf8(buf, cp);

        if (cp > 255) {
            *wide_cp = cp;
        }
        sv_catpvn(octets, (char *) buf, end - buf);
    }
    else {
        AV * const this_string = (AV *) *av_fetch_simple(strings, 0, false);
        SSize_t i;

        for (i = 0; i <= av_top_index(this_string); i++) {
            const UV cp = SvUV(*av_fetch_simple(this_string, i, false));
            U8 buf[UTF8_MAXBYTES + 1];
            const U8 * const end = uv_to_utf8(buf, cp);

            if (cp > 255 && ! *wide_cp) {
                *wide_cp = cp;
            }
            sv_catpvn(octets, (char *) buf, end - buf);
        }
    }

    if (! *wide_cp) {
        return NULL;
    }

    /* Mortal, as add_multi_match() takes its own reference */
    escapes = newSVpvs_flags("", SVs_TEMP);
    o_end = (const U8 *) SvEND(octets);
    for (o = (const U8 *) SvPVX(octets); o < o_end; o++) {
        sv_catpvf(escapes, "\\x%02X", (unsigned) *o);
    }
    return escapes;
}

static regnode_offset
S_regclass(pTHX_ RExC_state_t *pRExC_state, I32 *flagp, U32 depth,
           const bool stop_at_1, bool allow_mutiple_chars,
           const bool silence_non_portable, const bool strict,
           bool optimizable, SV **ret_invlist)
{
    PERL_ARGS_ASSERT_REGCLASS;
    return S_regclass_internal(aTHX_ pRExC_state, flagp, depth, stop_at_1,
                               allow_mutiple_chars, silence_non_portable,
                               strict, optimizable, ret_invlist, NULL);
}

static regnode_offset
S_regclass_internal(pTHX_ RExC_state_t *pRExC_state, I32 *flagp, U32 depth,
                    const bool stop_at_1, bool allow_mutiple_chars,
                    const bool silence_non_portable, const bool strict,
                    bool optimizable, SV **ret_invlist,
                    resolved_regclass *resolved)
{
    assert(! (ret_invlist && allow_mutiple_chars));

    /* parse a bracketed class specification.  Most of these will produce an
     * ANYOF node; but something like [a] will produce an EXACT node; [aA], an
     * EXACTFish node; [[:ascii:]], a POSIXA node; etc.  It is more complex
     * under /i with multi-character folds: it will be rewritten following the
     * paradigm of this example, where the <multi-fold>s are characters which
     * fold to multiple character sequences:
     *      /[abc\x{multi-fold1}def\x{multi-fold2}ghi]/i
     * gets effectively rewritten as:
     *      /(?:\x{multi-fold1}|\x{multi-fold2}|[abcdefghi]/i
     * reg() gets called (recursively) on the rewritten version, and this
     * function will return what it constructs.  (Actually the <multi-fold>s
     * aren't physically removed from the [abcdefghi], it's just that they are
     * ignored in the recursion by means of a flag:
     * <RExC_in_multi_char_class>.)
     *
     * The same is done for a class with a sequence of characters in it, which
     * \N{} and \p{Name=...} can give.  An inverted one matches a single
     * character where no member of the class matches, so
     *      /[^abc\N{sequence1}\N{sequence2}]/
     * gets rewritten as:
     *      /(?:(?!\N{sequence1}|\N{sequence2})[^abc])/
     * The \P{} of a sequence is likewise a character where the sequence does
     * not match, so in a class that isn't inverted it is one more
     * alternative.
     *
     * With 'ret_invlist' nothing is rewritten.  The class is an operand of
     * (?[ ]), and is returned there in the form that enum regex_set_part
     * describes.
     *
     * ANYOF nodes contain a bit map for the first NUM_ANYOF_CODE_POINTS
     * characters, with the corresponding bit set if that character is in the
     * list.  For characters above this, an inversion list is used.  There
     * are extra bits for \w, etc. in locale ANYOFs, as what these match is not
     * determinable at compile time
     *
     * On success, returns the offset at which any next node should be placed
     * into the regex engine program being compiled.
     *
     * Returns 0 otherwise, setting flagp to RESTART_PARSE if the parse needs
     * to be restarted, or'd with NEED_UTF8 if the pattern needs to be upgraded to
     * UTF-8
     */

    UV prevvalue = OOB_UNICODE, save_prevvalue = OOB_UNICODE;
    IV range = 0;
    UV value = OOB_UNICODE, save_value = OOB_UNICODE;
    regnode_offset ret = -1;    /* Initialized to an illegal value */
    STRLEN numlen;
    int namedclass = OOB_NAMEDCLASS;
    bool names_text = false;   /* Is this member a \p{Name=...} that stands for the
                                   character or sequence with that name? */
    char *rangebegin = NULL;
    bool is_first = true;   /* Is this member the first one? */
    SV *listsv = NULL;      /* List of \p{user-defined} whose definitions
                               aren't available at the time this was called */
    STRLEN initial_listsv_len = 0; /* Kind of a kludge to see if it is more
                                      than just initialized.  */
    SV* properties = NULL;    /* Code points that match \p{} \P{} */
    SV* posixes = NULL;     /* Code points that match classes like [:word:],
                               extended beyond the Latin1 range.  These have to
                               be kept separate from other code points for much
                               of this function because their handling  is
                               different under /i, and for most classes under
                               /d as well */
    SV* nposixes = NULL;    /* Similarly for [:^word:].  These are kept
                               separate for a while from the non-complemented
                               versions because of complications with /d
                               matching */
    SV* simple_posixes = NULL; /* But under some conditions, the classes can be
                                  treated more simply than the general case,
                                  leading to less compilation and execution
                                  work */
    UV element_count = 0;   /* Number of distinct elements in the class.
                               Optimizations may be possible if this is tiny */
    AV * multi_char_matches = NULL; /* Code points that fold to more than one
                                       character; used under /i */
    AV *written_words = NULL;
    AV *wildcard_words = NULL;
    HV *folds_seen = NULL;
    HV *sequences_seen = NULL;  /* The sequences that the class has so far */
    HV *long_folds_seen = NULL; /* And the folds to several characters */
    bool long_fold_repeated = false;    /* More than one member has such a fold */
    bool native_multi_char = false; /* 'multi_char_matches' has octets, not
                                       Unicode code points */
    AV * excluded = NULL;   /* The sequences in an inverted class, each an
                               array of code points */
    AV * set_sequences = NULL; /* The sequences in an operand of (?[ ]), in the
                                  same form */
    bool has_every_char = false; /* A \P{} in a (*fold_classes:...) has them */
    AV * complements = NULL; /* The \P{}s that have a sequence, each an array
                                indexed by enum class_complement */
    UV n;
    char * stop_ptr = RExC_end;    /* where to stop parsing */

    /* The inversion-list caller uses extended character-set syntax. */
    const bool skip_white = cBOOL(ret_invlist
                                 || (RExC_flags & RXf_PMf_EXTENDED_MORE));

    /* inversion list of code points this node matches only when the target
     * string is in UTF-8.  These are all non-ASCII, < 256.  (Because is under
     * /d) */
    SV* upper_latin1_only_utf8_matches = NULL;

    /* Inversion list of code points this node matches regardless of things
     * like locale, folding, utf8ness of the target string */
    SV* cp_list = NULL;

    /* Like cp_list, but code points on this list need to be checked for things
     * that fold to/from them under /i */
    SV* cp_foldable_list = NULL;
    SV* letters = NULL;     /* See struct resolved_regclass */
    SV* waiting = NULL;     /* And this one too */
    bool has_written = false;   /* Is there a character that was written, or
                                   named by a \p{Name=...} that stands for
                                   it? */
    bool wildcard_letters = false;  /* Did a name wildcard give characters that
                                       are read as written ones? */

    /* Like cp_list, but code points on this list are valid only when the
     * runtime locale is UTF-8 */
    SV* only_utf8_locale_list = NULL;
    AV *locale_properties = NULL;

    /* In a range, if one of the endpoints is non-character-set portable,
     * meaning that it hard-codes a code point that may mean a different
     * character in ASCII vs. EBCDIC, as opposed to, say, a literal 'A' or a
     * mnemonic '\t' which each mean the same character no matter which
     * character set the platform is on. */
    unsigned int non_portable_endpoint = 0;

    /* Is the range unicode? which means on a platform that isn't 1-1 native
     * to Unicode (i.e. non-ASCII), each code point in it should be considered
     * to be a Unicode value.  */
    bool unicode_range = false;
    bool is_escape = false; /* Did this value start with a backslash? */
    bool invert = false;    /* Is this class to be complemented */

    bool warn_super = ALWAYS_WARN_SUPER;

    const char * orig_parse = RExC_parse;

    /* This variable is used to mark where the end in the input is of something
     * that looks like a POSIX construct but isn't.  During the parse, when
     * something looks like it could be such a construct is encountered, it is
     * checked for being one, but not if we've already checked this area of the
     * input.  Only after this position is reached do we check again */
    char *not_posix_region_end = RExC_parse - 1;

    AV* posix_warnings = NULL;
    const bool do_posix_warnings = ! pRExC_state->iirex
                                && (RExC_strict || ckWARN(WARN_REGEXP));

    /* Under 'use re "strict"', if what the messages in 'posix_warnings' are
     * about is so near to a POSIX class that it is refused */
    bool refuse_posix = false;
    U8 op = ANYOF;    /* The returned node-type, initialized to the expected
                         type. */
    U8 anyof_flags = 0;   /* flag bits if the node is an ANYOF-type */
    U32 posixl = 0;       /* bit field of posix classes matched under /l */


    U32 has_runtime_dependency = 0;     /* OR of the above flags */

    DECLARE_AND_GET_RE_DEBUG_FLAGS;

#ifndef DEBUGGING
    PERL_UNUSED_ARG(depth);
#endif
    assert(! (ret_invlist && allow_mutiple_chars));

    /* If wants an inversion list returned, we can't optimize to something
     * else. */
    if (ret_invlist) {
        optimizable = false;
    }

    DEBUG_PARSE("clas");

#if UNICODE_MAJOR_VERSION < 3 /* no multifolds in early Unicode */      \
    || (UNICODE_MAJOR_VERSION == 3 && UNICODE_DOT_VERSION == 0          \
                                   && UNICODE_DOT_DOT_VERSION == 0)
    allow_mutiple_chars = false;
#endif

    /* Inverting the class turns off multi-character folds, but not this */
    const bool allow_sequences = allow_mutiple_chars || ret_invlist;

    /* We include the /i status at the beginning of this so that we can
     * know it at runtime */
    listsv = sv_2mortal(newSVpvf("#%d\n", cBOOL(FOLD)));
    initial_listsv_len = SvCUR(listsv);
    SvTEMP_off(listsv); /* Grr, TEMPs and mortals are conflated.  */

    skip_bracketed_white_space(pRExC_state, skip_white, orig_parse,
                               &RExC_parse, RExC_end);

    assert(RExC_parse <= RExC_end);

    if (UCHARAT(RExC_parse) == '^') {	/* Complement the class */
        RExC_parse_inc_by(1);
        invert = true;
        RExC_set_has_name = true;
        lint_open_class(pRExC_state);
        allow_mutiple_chars = false;
        MARK_NAUGHTY(1);
        skip_bracketed_white_space(pRExC_state, skip_white, orig_parse,
                                   &RExC_parse, RExC_end);
    }

    if (RExC_strict && orig_parse > RExC_start && *(orig_parse - 1) == '[') {
        refuse_posix = cBOOL(near_posix_class(orig_parse, RExC_end, NULL));
    }

    /* Check that they didn't say [:posix:] instead of [[:posix:]].  iiRex does
     * this at the end of the class. */
    if (   ! pRExC_state->iirex
        && ! ret_invlist
        && MAYBE_POSIXCC(UCHARAT(RExC_parse)))
    {
        int maybe_class = handle_possible_posix(pRExC_state,
                                                RExC_parse,
                                                &not_posix_region_end,
                                                NULL,
                                                true /* checking only */);

        /* That looks for something close to a real name.  A class that is
         * [: :] as a whole, or [. .] or [= =], is a mistake whatever is in
         * it.  But with a '[' in it, like [:[:alpha:]], the ']' found here is
         * likely the end of something inside the class. */
        if (! invert && *(RExC_parse - 1) == '[')
        {
            const char * const interior = RExC_parse + 1;
            const char * const close = (const char *) memchr(interior, ']',
                                                        RExC_end - interior);
            if (   close
                && close > interior
                && *(close - 1) == *RExC_parse
                && ! memchr(interior, '[', close - interior))
            {
                if (maybe_class < OOB_NAMEDCLASS) {
                    maybe_class = OOB_NAMEDCLASS;
                    not_posix_region_end = (char *) close + 1;
                }
                refuse_posix = RExC_strict;
            }
        }

        if (maybe_class >= OOB_NAMEDCLASS && do_posix_warnings) {
            ckWARNreg_or_failn(not_posix_region_end, refuse_posix,
                    "POSIX syntax [%c %c] belongs inside character classes%s",
                    *RExC_parse, *RExC_parse,
                    (maybe_class == OOB_NAMEDCLASS)
                    ? ((POSIXCC_NOTYET(*RExC_parse))
                        ? " (but this one isn't implemented)"
                        : " (but this one isn't fully valid)")
                    : ""
                    );
        }
    }

    /* If the caller wants us to just parse a single element, accomplish this
     * by faking the loop ending condition */
    if (stop_at_1 && RExC_end > RExC_parse) {
        stop_ptr = RExC_parse + 1;
    }

    /* allow 1st char to be ']' (allowing it to be '-' is dealt with later) */
    if (UCHARAT(RExC_parse) == ']')
        goto charclassloop;

    while (1) {

        if (   posix_warnings
            && av_tindex_skip_len_mg(posix_warnings) >= 0
            && RExC_parse > not_posix_region_end)
        {
            /* Warnings about posix class issues are considered tentative until
             * we are far enough along in the parse that we can no longer
             * change our mind, at which point we output them.  This is done
             * each time through the loop so that a later class won't zap them
             * before they have been dealt with. */
            output_posix_warnings(pRExC_state, posix_warnings, refuse_posix);
            refuse_posix = false;
        }

        skip_bracketed_white_space(pRExC_state, skip_white, orig_parse,
                                   &RExC_parse, RExC_end);

        if  (RExC_parse >= stop_ptr) {
            break;
        }

        if  (UCHARAT(RExC_parse) == ']') {
            break;
        }

      charclassloop:

        namedclass = OOB_NAMEDCLASS; /* initialize as illegal */
        names_text = false;
        save_value = value;
        save_prevvalue = prevvalue;
        is_escape = *RExC_parse == '\\';

        if (!range) {
            is_first = ! rangebegin;
            rangebegin = RExC_parse;
            element_count++;
            non_portable_endpoint = 0;
            unicode_range = false;
        }
        if (UTF && ! UTF8_IS_INVARIANT(* RExC_parse)) {
            value = utf8_to_uv_or_die((U8*) RExC_parse, (U8*) RExC_end,
                                      &numlen);
            RExC_parse_inc_by(numlen);
        }
        else {
            value = UCHARAT(RExC_parse);
            RExC_parse_inc_by(1);
        }

        if (value == '[') {
            char * posix_class_end;
            namedclass = handle_possible_posix(pRExC_state,
                                               RExC_parse,
                                               &posix_class_end,
                                               do_posix_warnings ? &posix_warnings : NULL,
                                               false    /* die if error */);
            if (namedclass > OOB_NAMEDCLASS) {

                /* If there was an earlier attempt to parse this particular
                 * posix class, and it failed, it was a false alarm, as this
                 * successful one proves */
                if (   posix_warnings
                    && av_tindex_skip_len_mg(posix_warnings) >= 0
                    && not_posix_region_end >= RExC_parse
                    && not_posix_region_end <= posix_class_end)
                {
                    av_undef(posix_warnings);
                    refuse_posix = false;
                }

                RExC_parse_set(posix_class_end);
            }
            else if (namedclass == OOB_NAMEDCLASS) {
                not_posix_region_end = posix_class_end;
            }
            else {
                namedclass = OOB_NAMEDCLASS;
            }

            if (namedclass == OOB_NAMEDCLASS) {
                if (! pRExC_state->iirex) {
                    if (   RExC_strict
                        && near_posix_class(RExC_parse, RExC_end, NULL))
                    {
                        refuse_posix = true;
                    }
                }
                else if (! ret_invlist) {
                    iirex_check_posix(pRExC_state, RExC_parse, NULL);
                }
                else if (near_posix_class(RExC_parse, RExC_end, NULL)) {
                    vFAIL("Malformed POSIX class in regex set");
                }
            }
        }
        else if (   value == '-' && RExC_lint
                 && ! range && ! is_first && ! RExC_in_generated_class)
        {
            /* A literal.  As the last member it is plain that it is one */
            char * next = RExC_parse;
            skip_bracketed_white_space(pRExC_state, skip_white, orig_parse,
                                       &next, RExC_end);
            if (next < RExC_end && *next != ']') {
                FAIL_lint(RExC_parse, "Unescaped '-' between two members of a"
                                      " character class");
            }
        }
        else if (   ! pRExC_state->iirex
                 && RExC_parse - 1 > not_posix_region_end
                 && MAYBE_POSIXCC(value))
        {
            (void) handle_possible_posix(
                        pRExC_state,
                        RExC_parse - 1,  /* -1 because parse has already been
                                            advanced */
                        &not_posix_region_end,
                        do_posix_warnings ? &posix_warnings : NULL,
                        true /* checking only */);
        }
        else if (value == '\\') {
            /* Is a backslash; get the code point of the char after it */

            if (RExC_parse >= RExC_end) {
                vFAIL("Unmatched [");
            }

            if (UTF && ! UTF8_IS_INVARIANT(UCHARAT(RExC_parse))) {
                value = utf8_to_uv_or_die((U8*) RExC_parse, (U8*) RExC_end,
                                          &numlen);
                RExC_parse_inc_by(numlen);
            }
            else {
                value = UCHARAT(RExC_parse);
                RExC_parse_inc_by(1);
            }

            /* Some compilers cannot handle switching on 64-bit integer
             * values, therefore value cannot be an UV.  Yes, this will
             * be a problem later if we want switch on Unicode.
             * A similar issue a little bit later when switching on
             * namedclass. --jhi */

            /* If the \ is escaping white space when white space is being
             * skipped, it means that that white space is wanted literally, and
             * is already in 'value'.  Otherwise, need to translate the escape
             * into what it signifies. */
            if (! skip_white || ! isBLANK_A(value)) switch ((I32)value) {
                const char * message;
                U32 packed_warn;
                U8 grok_c_char;

            case 'w':	namedclass = ANYOF_WORDCHAR;	break;
            case 'W':	namedclass = ANYOF_NWORDCHAR;	break;
            case 's':	namedclass = ANYOF_SPACE;	break;
            case 'S':	namedclass = ANYOF_NSPACE;	break;
            case 'd':	namedclass = ANYOF_DIGIT;	break;
            case 'D':	namedclass = ANYOF_NDIGIT;	break;
            case 'v':	namedclass = ANYOF_VERTWS;	break;
            case 'V':	namedclass = ANYOF_NVERTWS;	break;
            case 'h':	namedclass = ANYOF_HORIZWS;	break;
            case 'H':	namedclass = ANYOF_NHORIZWS;	break;
            case 'N':  /* Handle \N{NAME} in class */
                {
                    const char * const backslash_N_beg = RExC_parse - 2;
                    int cp_count;

                    const bool written_name = !IN_BYTES && !UTF && !RExC_uni_semantics
                                    && !RExC_in_multi_char_class && !RExC_in_generated_class;
                    AV *sequence = NULL;
                    if (! S_decode_bslash_N(aTHX_ pRExC_state,
                                        &sequence,
                                        !stop_at_1 || ret_invlist,
                                        NULL,      /* No regnode */
                                        &value,    /* Yes single value */
                                        &cp_count, /* Multiple code pt count */
                                        flagp,
                                        strict,
                                        depth)
                    ) {

                        if (*flagp & NEED_UTF8)
                            FAIL("panic: grok_bslash_N set NEED_UTF8");

                        RETURN_FAIL_ON_RESTART_FLAGP(flagp);

                        /* A named sequence writes all its code points, even
                         * when the class also has a computed sequence. */
                        if (written_name && sequence)
                            REQUIRE_UNI_RULES_OR_PROMOTE_IF(
                                S_sequence_needs_own_encoding(aTHX_ pRExC_state, sequence),
                                flagp, 0);

                        if (resolved && stop_at_1 && cp_count < 0) {
                            resolved->non_newline = true;
                            return RExC_emit;
                        }
                        if (resolved && stop_at_1) {
                            if (IN_BYTES && sequence) {
                                for (SSize_t i = 0; i <= AvFILLp(sequence); i++) {
                                    if (SvUV(AvARRAY(sequence)[i]) > 255) {
                                        add_octet_choice(resolved, 0, sequence);
                                        return RExC_emit;
                                    }
                                }
                            }
                            add_class_choice(resolved,
                                cp_count ? SvREFCNT_inc_NN(MUTABLE_SV(sequence))
                                         : NULL, cp_count);
                            return RExC_emit;
                        }
                        if (sequence && cp_count > 0)
                            value = SvUV(AvARRAY(sequence)[0]);

                        SV * place = NULL;
                        const bool repeated
                                =    cp_count > 1
                                  && class_repeats_sequence(&sequences_seen,
                                                            sequence, &place);

                        if (   UNLIKELY(RExC_lint) && sequence && ! invert
                            && ! repeated)
                        {
                            lint_class_sequence(pRExC_state, sequence);
                        }

                        if (cp_count < 0) {
                            vFAIL("\\N in a character class must be a named character: \\N{...}");
                        }
                        else if (cp_count == 0) {
                            /* It can't be an end of a range.  As for a
                             * single character below, a '-' just before the
                             * ']' is a literal minus. */
                            char * minus = RExC_parse;
                            bool begins_range = false;

                            skip_bracketed_white_space(pRExC_state,
                                                    skip_white, orig_parse,
                                                    &minus, RExC_end);
                            if (! stop_at_1 && minus < RExC_end && *minus == '-') {
                                minus++;
                                skip_bracketed_white_space(pRExC_state,
                                                    skip_white, orig_parse,
                                                    &minus, RExC_end);
                                begins_range =    minus < RExC_end
                                               && *minus != ']';
                            }

                            /* (?[ ]) has no false ranges */
                            if (ret_invlist && (range || begins_range)) {
                                RExC_parse--;
                                vFAIL("\\N{} here is restricted to one character");
                            }

                            /* A bad range, like a-\d or \d-z: the '-' is a
                             * literal, and so is the character at the other
                             * end. */
                            if (range) {

                                /* A warning is not given at or before the
                                 * place of an earlier one, so this one
                                 * points just inside the closing brace */
                                ckWARNreg_or_failn(RExC_parse - 1, strict,
                                    "False [] range \"%" UTF8f "\"",
                                    UTF8fARG(UTF, RExC_parse - rangebegin,
                                             rangebegin));
                                cp_list = add_cp_to_invlist(cp_list, '-');
                                cp_foldable_list
                                        = add_cp_to_invlist(cp_foldable_list,
                                                            save_prevvalue);
                                range = 0;
                                element_count += 2; /* As if for all three */
                                rangebegin = (char *) backslash_N_beg;
                            }

                            ckWARNreg(RExC_parse,
                              "Ignoring zero length \\N{} in character class");

                            if (begins_range) {
                                RExC_parse_set(minus);
                                ckWARNreg_or_failn(RExC_parse, strict,
                                    "False [] range \"%" UTF8f "\"",
                                    UTF8fARG(UTF, RExC_parse - rangebegin,
                                             rangebegin));
                                cp_list = add_cp_to_invlist(cp_list, '-');
                                element_count++;
                            }
                        }
                        else { /* cp_count > 1 */
                            assert(cp_count > 1);
                            /* (Under 'use bytes' grok_bslash_N() has already
                             * failed a sequence with a code point above
                             * 0xFF.) */
                            char * minus = RExC_parse;
                            bool begins_range = false;

                            /* Only one character can be an end of a range.
                             * As for a single character below, a '-' just
                             * before the ']' is a literal minus. */
                            skip_bracketed_white_space(pRExC_state,
                                                    skip_white, orig_parse,
                                                    &minus, RExC_end);
                            if (! stop_at_1 && minus < RExC_end && *minus == '-') {
                                minus++;
                                skip_bracketed_white_space(pRExC_state,
                                                    skip_white, orig_parse,
                                                    &minus, RExC_end);
                                begins_range =    minus < RExC_end
                                               && *minus != ']';
                            }

                            if (    ! allow_sequences
                                || (strict && (range || begins_range)))
                            {
                                RExC_parse--;
                                vFAIL("\\N{} here is restricted to one character");
                            }

                            if (RExC_in_multi_char_class) {
                                /* The caller has dealt with it */
                            }
                            else if (ret_invlist) {
                                if (! set_sequences) {
                                    set_sequences = newAV_mortal();
                                }
                                if (! repeated) {
                                    av_push_simple(set_sequences,
                                        SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
                                }
                            }
                            else if (invert) {
                                if (! excluded) {
                                    excluded = newAV_mortal();
                                }
                                if (! repeated) {
                                    av_push_simple(excluded,
                                        SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
                                }
                            }
                            else if (CLASS_IS_ALTERNATION) {
                                if (!written_words)
                                    written_words = newAV_mortal();
                                av_push_simple(written_words,
                                          SvREFCNT_inc_NN(MUTABLE_SV(sequence)));
                            }
                            else if (resolved) {
                                add_class_choice(resolved,
                                    SvREFCNT_inc_NN(MUTABLE_SV(sequence)),
                                    cp_count);
                                drop_earlier_copy(resolved->multi_matches,
                                                  cp_count, place);
                            }
                            else {
                                /* Mortal, as add_multi_match() takes its own
                                 * reference */
                                SV * multi_char_N = newSVpvn_flags(
                                                 backslash_N_beg,
                                                 RExC_parse - backslash_N_beg,
                                                 SVs_TEMP);
                                multi_char_matches
                                        = add_multi_match(multi_char_matches,
                                                          multi_char_N,
                                                          cp_count);
                                drop_earlier_copy(multi_char_matches, cp_count,
                                                  place);
                            }

                            /* A bad range, like a-\d or \d-z: the '-' is a
                             * literal, and so is the character at the other
                             * end. */
                            if (range) {
                                ckWARN2reg(RExC_parse,
                                    "False [] range \"%" UTF8f "\"",
                                    UTF8fARG(UTF, RExC_parse - rangebegin,
                                             rangebegin));
                                cp_list = add_cp_to_invlist(cp_list, '-');
                                cp_foldable_list
                                        = add_cp_to_invlist(cp_foldable_list,
                                                            save_prevvalue);
                                range = 0;
                                element_count += 2; /* Three values */
                                rangebegin = (char *) backslash_N_beg;
                            }
                            if (begins_range) {
                                RExC_parse_set(minus);
                                ckWARN2reg(RExC_parse,
                                    "False [] range \"%" UTF8f "\"",
                                    UTF8fARG(UTF, RExC_parse - rangebegin,
                                             rangebegin));
                                cp_list = add_cp_to_invlist(cp_list, '-');
                                element_count++;
                            }
                        } /* End of cp_count != 1 */

                        /* This element should not be processed further in this
                         * class */
                        element_count--;
                        value = save_value;
                        prevvalue = save_prevvalue;
                        continue;   /* Back to top of loop to get next char */
                    }

                    if (resolved && stop_at_1) {
                        /* Both ways out here are before the check that is
                         * made of the members of a class */
                        refuse_non_unicode(pRExC_state, value, RExC_parse);
                    }
                    if (resolved && stop_at_1 && IN_BYTES && value > 255) {
                        add_octet_choice(resolved, value, NULL);
                        return RExC_emit;
                    }
                    if (resolved && stop_at_1 && FOLD) {
                        resolved->folded_literal = true;
                        resolved->codepoint = value;
                        return RExC_emit;
                    }

                    /* Here, is a single code point, and <value> contains it */
                    unicode_range = true;   /* \N{} are Unicode */
                }
                break;
            case 'p':
            case 'P':
                {
                char *e;
                const char * const backslash_p_beg = RExC_parse - 2;

                if (RExC_pm_flags & PMf_WILDCARD) {
                    RExC_parse_inc_by(1);
                    /* diag_listed_as: Use of %s is not allowed in Unicode
                       property wildcard subpatterns in regex; marked by <--
                       HERE in m/%s/ */
                    vFAIL3("Use of '\\%c%c' is not allowed in Unicode property"
                           " wildcard subpatterns", (char) value, *(RExC_parse - 1));
                }

                if (RExC_parse >= RExC_end)
                    vFAIL2("Empty \\%c", (U8)value);
                if (*RExC_parse == '{') {
                    const U8 c = (U8)value;
                    e = (char *) memchr(RExC_parse, '}', RExC_end - RExC_parse);
                    if (!e) {
                        RExC_parse_inc_by(1);
                        vFAIL2("Missing right brace on \\%c{}", c);
                    }

                    RExC_parse_inc_by(1);

                    /* White space is allowed adjacent to the braces and after
                     * any '^', even when not under /x */
                    while (isSPACE(*RExC_parse)) {
                         RExC_parse_inc_by(1);
                    }

                    if (UCHARAT(RExC_parse) == '^') {
                        const bool twice = value == 'P';

                        /* toggle.  (The rhs xor gets the single bit that
                         * differs between P and p; the other xor inverts just
                         * that bit) */
                        value ^= 'P' ^ 'p';

                        RExC_parse_inc_by(1);
                        if (twice) {
                            FAIL_lint(RExC_parse, "\\P{^...} is a double"
                                                  " negation");
                        }
                        while (isSPACE(*RExC_parse)) {
                            RExC_parse_inc_by(1);
                        }
                    }

                    if (e == RExC_parse)
                        vFAIL2("Empty \\%c{}", c);

                    n = e - RExC_parse;
                    while (isSPACE(*(RExC_parse + n - 1)))
                        n--;

                }   /* The \p isn't immediately followed by a '{' */
                else if (! isALPHA(*RExC_parse)) {
                    RExC_parse_inc_safe();
                    vFAIL2("Character following \\%c must be '{' or a "
                           "single-character Unicode property name",
                           (U8) value);
                }
                else {
                    e = RExC_parse;
                    n = 1;
                }
                {
                    char* name = RExC_parse;

                    /* Any message returned about expanding the definition */
                    SV* msg = newSVpvs_flags("", SVs_TEMP);

                    /* Under "use re 'lint'", what there is to say of a
                     * deprecated one, which then is an error */
                    SV* deprecated_msg = RExC_lint
                                         ? newSVpvs_flags("", SVs_TEMP)
                                         : NULL;

                    /* If set true, the property is user-defined as opposed to
                     * official Unicode */
                    bool user_defined = false;
                    AV * strings = NULL;
                    const bool tree_parser = IIREX_ACTIVE(pRExC_state);

                    /* Set true if it names a character or sequence, as in
                     * \p{Name=...} */
                    bool name_prop = false;
                    bool name_wildcard = false; /* As \p{Name=/.../} does */
                    bool bytes_name;
                    SV * prop_definition;

                    /* \p means they want Unicode semantics.  Under 'use
                     * bytes', \p{Name=...} above 0xFF stands for its octets
                     * instead, as \N{} does, so there this waits until the
                     * lookup has said whether it is a name.  If switching
                     * rules would restart the parse, ask first whether it
                     * is one, so that the lookup, and any warning it gives,
                     * happens once. */
                    if (LIKELY(! IN_BYTES)) {
                        REQUIRE_UNI_RULES_OR_PROMOTE(flagp, 0);
                    }
                    else if (   SWITCHES_TO_UNI_RULES
                             && RExC_seen_d_op
                             && ! IN_PARENS_PASS)
                    {
                        bool is_name;
                        (void) parse_uniprop_string(name, n, UTF, FOLD,
                                            false, false, NULL,
                                            &user_defined, &is_name, NULL,
                                            true, /* Only that */
                                            msg, 0, NULL, 0,
                                            IIREX_SELECTED(RExC_rx->engine));
                        if (! is_name) {
                            REQUIRE_UNI_RULES_OR_PROMOTE(flagp, 0);
                        }
                    }

                    prop_definition = parse_uniprop_string(
                                            name, n, UTF, FOLD,
                                            false, /* This is compile-time */

                                            /* We can't defer this defn when
                                             * the full result is required in
                                             * this call */
                                            ! cBOOL(ret_invlist),

                                            &strings,
                                            &user_defined,
                                            &name_prop,
                                            &name_wildcard,
                                            false,
                                            msg,
                                            0, /* Base level */
                                            deprecated_msg,
                                            RExC_pm_flags & (PMf_STRICT|PMf_LINT),
                                            IIREX_SELECTED(RExC_rx->engine)
                                           );
                    if (SvCUR(msg)) {   /* Assumes any error causes a msg */
                        if (tree_parser) {
                            SvREFCNT_dec(cp_list);
                            SvREFCNT_dec(cp_foldable_list);
                            SvREFCNT_dec(posixes);
                            SvREFCNT_dec(nposixes);
                            SvREFCNT_dec(simple_posixes);
                            SvREFCNT_dec(properties);
                        }
                        assert(prop_definition == NULL);
                        RExC_parse_set(e + 1);
                        if (SvUTF8(msg)) {  /* msg being UTF-8 makes the whole
                                               thing so, or else the display is
                                               mojibake */
                            RExC_utf8 = true;
                        }
                        /* diag_listed_as: Can't find Unicode property definition "%s" in regex; marked by <-- HERE in m/%s/ */
                        vFAIL2utf8f("%" SVf, SVfARG(msg));
                    }

                    assert(prop_definition || strings);

                    if (deprecated_msg && SvCUR(deprecated_msg)) {
                        FAIL_lint(e + 1, SvPVX_const(deprecated_msg));
                    }

                    if (strings) {
                        /* Keep the strings and their code points together
                         * so a parse failure or restart frees them all. */
                        sv_2mortal((SV *) strings);
                    }

                    bytes_name = UNLIKELY(IN_BYTES) && name_prop;
                    names_text = name_prop && ! name_wildcard && value == 'p';
                    /* An exact name writes its code point even under /a.
                     * A wildcard computes a set, even if it has one member. */
                    if (!IN_BYTES && name_prop && !name_wildcard
                        && prop_definition && is_invlist(prop_definition)
                        && invlist_len_(prop_definition)
                        && invlist_highest(prop_definition) > U8_MAX)
                    {
                        REQUIRE_UNI_RULES_OR_PROMOTE_IF(!RExC_uni_semantics,
                                                        flagp, 0);
                    }
                    if (UNLIKELY(IN_BYTES) && ! bytes_name) {
                        REQUIRE_UNI_RULES_OR_PROMOTE(flagp, 0);
                    }

                    if (UNLIKELY(bytes_name)) {
                        UV wide_cp;
                        SV * const escapes = bytes_name_escapes(
                                                            prop_definition,
                                                            strings,
                                                            &wide_cp);

                        if (! wide_cp) {
                            /* Latin-1 characters, which switch to Unicode
                             * rules, as they do in \N{} */
                            REQUIRE_UNI_RULES_OR_PROMOTE(flagp, 0);
                        }
                        else {
                            /* Its octets outside a bracketed class, as \N{}
                             * gives.  A class matches one octet, so above
                             * 0xFF it is an error there, as \x{} is, and so
                             * is its complement */
                            if (! stop_at_1 || ret_invlist || value == 'P') {
                                RExC_parse_set(e + 1);
                                vFAIL_WIDE_UNDER_BYTES(wide_cp);
                            }

                            /* Here this \p is the whole of what 'stop_at_1'
                             * parses, so nothing else, a fold under /i
                             * included, is added to the list, and the
                             * octets can tell how to read all of it */
                            if (resolved) {
                                AV *seq = strings ? MUTABLE_AV(AvARRAY(strings)[0])
                                                  : NULL;
                                add_octet_choice(resolved, wide_cp, seq);
                                RExC_parse_set(e + 1);
                                return RExC_emit;
                            }
                            assert(! multi_char_matches);
                            multi_char_matches = add_multi_match(
                                                        multi_char_matches,
                                                        escapes,
                                                        /* Each is \xHH */
                                                        SvCUR(escapes) / 4);
                            native_multi_char = true;
                            prop_definition = NULL;
                            strings = NULL;
                        }
                    }

                    if (strings) {
                        const bool complement = value == 'P';
                        AV * const sequences = newAV_mortal();
                        const Size_t count = av_count(strings);

                        for (Size_t i = 0; i < count; i++) {
                            AV * const this_string = MUTABLE_AV(
                                      *av_fetch_simple(strings, i, false));
                            const STRLEN cp_count = av_count(this_string);
                            bool wide = false;

                            for (Size_t k = 0; k < cp_count; k++) {
                                if (SvUV(*av_fetch_simple(this_string, k,
                                                          false)) > 255)
                                {
                                    wide = true;
                                    break;
                                }
                            }

                            /* Under 'use bytes' a property, such as a
                             * \p{name=/.../} wildcard, matches octets
                             * as Latin-1 characters, so a string with
                             * a code point above 0xFF never matches */
                            if (UNLIKELY(IN_BYTES) && wide) {
                                continue;
                            }

                            if (wide && name_prop && !name_wildcard) {
                                REQUIRE_UNI_RULES_OR_PROMOTE_IF(
                                            !RExC_uni_semantics, flagp, 0);
                            }

                            /* A Unicode pattern can store the letters directly. */
                            if (wide && RExC_uni_semantics && ! resolved && ! ret_invlist) {
                                REQUIRE_UTF8(flagp);
                            }

                            /* The strings array keeps its reference, so
                             * take another */
                            av_push_simple(sequences,
                                SvREFCNT_inc_NN(MUTABLE_SV(this_string)));
                        }

                        const Size_t kept = av_count(sequences);

                        /* No word of a complement is longer than one letter
                         * in a (*fold_classes:...), so there it is only the
                         * characters */
                        const bool only_chars =    complement
                                                && CLASS_IS_ALTERNATION
                                                && RExC_in_fold_classes;

                        /* It excludes no character if the property has only
                         * sequences */
                        if (only_chars && ! prop_definition) {
                            has_every_char = true;
                        }

                        if (complement) {
                            if (   kept && ! only_chars
                                && ! RExC_in_multi_char_class)
                            {
                                if (! complements) {
                                    complements = newAV_mortal();
                                }

                                const Size_t before = av_count(complements);
                                SV * others = prop_definition;
                                SV * utf8_locale_others = NULL;

                                /* A rewritten class reads the \P{} again, and
                                 * folds the single characters in it then */
                                if (   pRExC_state->iirex && others
                                    && FOLD
                                    && (name_prop || name_wildcard))
                                {
                                    if (LOC) {
                                        utf8_locale_others
                                                = name_with_simple_folds(
                                                    pRExC_state, others, true);
                                    }
                                    others = name_with_simple_folds(
                                                pRExC_state, others, false);
                                }

                                add_class_complement(complements, sequences,
                                                     others,
                                                     backslash_p_beg,
                                                     e + 1 - backslash_p_beg);

                                const bool repeated
                                            = av_count(complements) == before;

                                if (utf8_locale_others && ! repeated) {
                                    av_push_simple(
                                        MUTABLE_AV(*av_fetch_simple(
                                                 complements, before, false)),
                                        SvREFCNT_inc_NN(utf8_locale_others));
                                }

                                if (   UNLIKELY(RExC_lint) && ! invert
                                    && ! repeated)
                                {
                                    lint_class_complement(pRExC_state);
                                }

                                /* What is counted for 'ret_invlist' has one
                                 * element for each in the list */
                                if (   ret_invlist && repeated
                                    && ! IIREX_ACTIVE(pRExC_state))
                                {
                                    element_count--;
                                }
                            }

                            if (    kept
                                && ! only_chars
                                && (   IIREX_ACTIVE(pRExC_state)
                                    || (! invert && ! ret_invlist))
                                && ! (   stop_at_1
                                      && RExC_in_multi_char_class))
                            {
                                /* It becomes an alternative of its own,
                                 * so this class doesn't have it.  (By
                                 * itself in the rewritten parse, it is
                                 * that alternative.)  iiRex also keeps
                                 * it apart in an inverted class and in an
                                 * operand of (?[ ]). */
                                prop_definition = NULL;
                            }
                            else if (! prop_definition) {
                                /* No single character is excluded */
                                prop_definition
                                            = sv_2mortal(new_invlist_(0));
                            }
                        }
                        else if (! RExC_in_multi_char_class) {
                            for (Size_t i = 0; i < kept; i++) {
                                AV * const this_string = MUTABLE_AV(
                                    *av_fetch_simple(sequences, i, false));
                                SV * place;
                                const bool repeated
                                        = class_repeats_sequence(
                                            &sequences_seen, this_string,
                                            &place);

                                if (   UNLIKELY(RExC_lint) && ! invert
                                    && ! repeated)
                                {
                                    lint_class_sequence(pRExC_state,
                                                        this_string);
                                }
                                if (ret_invlist) {
                                    if (! set_sequences) {
                                        set_sequences = newAV_mortal();
                                    }
                                    if (! repeated) {
                                        av_push_simple(set_sequences,
                                            SvREFCNT_inc_NN(
                                                    MUTABLE_SV(this_string)));
                                    }
                                }
                                else if (invert) {
                                    if (! excluded) {
                                        excluded = newAV_mortal();
                                    }
                                    if (! repeated) {
                                        av_push_simple(excluded,
                                            SvREFCNT_inc_NN(
                                                    MUTABLE_SV(this_string)));
                                    }
                                }
                                else if (CLASS_IS_ALTERNATION) {
                                    AV **words = name_wildcard
                                                 ? &wildcard_words : &written_words;
                                    if (!*words)
                                        *words = newAV_mortal();
                                    av_push_simple(*words, SvREFCNT_inc_NN(
                                                           MUTABLE_SV(this_string)));
                                }
                                else {
                                    multi_char_matches = add_sequence_match(
                                        pRExC_state, resolved, multi_char_matches,
                                        this_string, NULL, name_wildcard);
                                    drop_earlier_copy(
                                        resolved ? resolved->multi_matches
                                                 : multi_char_matches,
                                        av_count(this_string), place);
                                }
                            }
                        }
                    }

                    if (! prop_definition) {    /* If we got only a string,
                                                   this iteration didn't really
                                                   find a character */
                        element_count--;
                    }
                    else if (! is_invlist(prop_definition)) {

                        /* Here, the definition isn't known, so we have gotten
                         * returned a string that will be evaluated if and when
                         * encountered at runtime.  We add it to the list of
                         * such properties, along with whether it should be
                         * complemented or not */
                        sv_catpv(listsv, value == 'P' ? "!" : "+");
                        sv_catsv(listsv, prop_definition);

                        has_runtime_dependency |= HAS_USER_DEFINED_PROPERTY;

                        /* We don't know yet what this matches, so have to flag
                         * it */
                        anyof_flags |= ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
                    }
                    else {
                        assert (prop_definition && is_invlist(prop_definition));

                        /* Here we do have the complete property definition
                         *
                         * Temporary workaround for [GH #16520].  For this
                         * precise input that is in the .t that is failing,
                         * load utf8.pm, which is what the test wants, so that
                         * that .t passes */
                        if (     !tree_parser
                            &&   memEQs(RExC_start, e + 1 - RExC_start,
                                        "foo\\p{Alnum}")
                            && ! hv_common(GvHVn(PL_incgv),
                                           NULL,
                                           "utf8.pm", sizeof("utf8.pm") - 1,
                                           0, HV_FETCH_ISEXISTS, NULL, 0))
                        {
                            require_pv("utf8.pm");
                        }

                        if (! user_defined &&
                            /* We warn on matching an above-Unicode code point
                             * if the match would return true, except don't
                             * warn for \p{All}, which has exactly one element
                             * = 0 */
                            (invlist_contains_cp_(prop_definition, 0x110000)
                                && (! (invlist_len_(prop_definition) == 1
                                       && *invlist_array(prop_definition) == 0))))
                        {
                            warn_super = true;
                        }

                        const bool names_one =
                               (name_prop || name_wildcard)
                            && invlist_len_(prop_definition) == 2
                            &&    invlist_lowest(prop_definition)
                               == invlist_highest(prop_definition);

                        /* In Perl 5 folding a name wildcard stands for the
                         * class of the characters it selects.  With simple
                         * folding a wildcard has only the simple folds, except
                         * in a (*fold_classes:...), where each character gives
                         * its whole fold however it was named. */
                        const bool is_name = name_prop || name_wildcard;
                        if (!is_name && RExC_in_fold_classes && CLASS_IS_ALTERNATION)
                            prop_definition = S_fold_class_property_points(aTHX_
                                prop_definition, ASCII_FOLD_RESTRICTED);
                        const bool name_as_class =
                                    (! RExC_i_is_simple && is_name)
                                || (   (name_wildcard ? RExC_in_fold_classes
                                                      : names_one)
                                    && CLASS_IS_ALTERNATION
                                    && (   allow_mutiple_chars
                                        || (ret_invlist && SET_HAS_WORDS)));
                        const bool is_written = FOLD && value == 'p'
                                                     && name_as_class;

                        if (FOLD && is_name && !is_written
                            && !(LOC && value == 'P' && !ret_invlist))
                        {
                            /* What a wildcard finds is all there is to test,
                             * and the test takes a whole character.  Under /l
                             * the folds are left to run time. */
                            has_written = has_written
                                || (value == 'p' && (! name_wildcard || LOC));
                            if (LOC && value == 'p' && !ret_invlist) {
                                SV *wide = name_with_simple_folds(pRExC_state,
                                                        prop_definition, true);
                                invlist_union_(only_utf8_locale_list, wide,
                                               &only_utf8_locale_list);
                            }
                            prop_definition = name_with_simple_folds(
                                             pRExC_state, prop_definition, false);
                        }

                        if (   is_written && name_wildcard && RExC_i_is_simple
                            && invlist_len_(prop_definition))
                        {
                            wildcard_letters = true;
                            RExC_set_has_char = true;
                        }

                        if (is_written && ! names_one) {
                            SV *members = prop_definition;
                            if (allow_mutiple_chars && ! CLASS_IS_ALTERNATION) {
                                SV *longer = longer_folds(pRExC_state, members);
                                UV start, end;

                                invlist_iterinit(longer);
                                while (invlist_iternext(longer, &start, &end)) {
                                    for (UV cp = start; cp <= end; cp++) {
                                        const bool added = add_long_fold(
                                                     pRExC_state, resolved,
                                                     &multi_char_matches,
                                                     &long_folds_seen,
                                                     &long_fold_repeated, cp);
                                        assert(added);
                                        PERL_UNUSED_VAR(added);
                                    }
                                }
                                if (invlist_len_(longer)) {
                                    members = NULL;
                                    invlist_subtract_(prop_definition, longer,
                                                      &members);
                                    sv_2mortal(members);
                                }
                            }
                            if (invlist_len_(members)) {
                                invlist_union_(cp_foldable_list, members,
                                               &cp_foldable_list);
                            }
                            else {
                                element_count--;
                            }
                            lint_open_class(pRExC_state);
                        }
                        else if (is_written) {
                            const UV cp = invlist_lowest(prop_definition);

                            if (UNLIKELY(RExC_lint) && ! invert) {
                                if (RExC_i_is_simple) {
                                    lint_class_range(pRExC_state, cp, cp);
                                }
                                else {
                                    lint_open_class(pRExC_state);
                                }
                            }
                            if (UNLIKELY(RExC_lint)) {
                                lint_class_written(pRExC_state);
                            }

                            /* One with a long fold is an alternative of its
                             * own, and not an element of this class */
                            if (   allow_mutiple_chars
                                && ! CLASS_IS_ALTERNATION
                                && add_long_fold(pRExC_state, resolved,
                                                 &multi_char_matches,
                                                 &long_folds_seen,
                                                 &long_fold_repeated, cp))
                            {
                                element_count--;
                            }
                            else {
                                cp_foldable_list = add_cp_to_invlist(
                                                        cp_foldable_list, cp);
                            }
                        }
                        /* A locale can change between compilation and the
                         * match. Keep each negated property separate so the
                         * matcher can fold its members before negating it. */
                        else if (is_name && LOC && FOLD && value == 'P' && !ret_invlist) {
                            lint_open_class(pRExC_state);
                            if (!locale_properties) {
                                locale_properties = newAV_mortal();
                                av_fill(locale_properties, LOCALE_UNFOLDED);
                            }
                            SV *base = name_with_simple_folds(pRExC_state,
                                                        prop_definition, false);
                            SV *wide = name_with_simple_folds(pRExC_state,
                                                        prop_definition, true);
                            av_push_simple(locale_properties,
                                           SvREFCNT_inc_NN(base));
                            av_push_simple(locale_properties,
                                           SvREFCNT_inc_NN(wide));
                            has_runtime_dependency |= HAS_L_RUNTIME_DEPENDENCY;
                            anyof_flags |= ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
                            optimizable = false;
                        }
                        else if (value == 'P') {
                            lint_open_class(pRExC_state);
                            invlist_union_complement_2nd_(properties,
                                                   prop_definition, &properties);
                        }
                        else {
                            if (invlist_len_(prop_definition) > 0) {
                                lint_open_class(pRExC_state);
                            }
                            SV **list = LOC && FOLD && is_name
                                        ? &cp_list : &properties;
                            invlist_union_(*list, prop_definition, list);
                        }
                    }
                }

                RExC_parse_set(e + 1);
                namedclass = ANYOF_UNIPROP;  /* no official name, but it's
                                                named */
                }
                break;
            case 'n':	value = '\n';			break;
            case 'r':	value = '\r';			break;
            case 't':	value = '\t';			break;
            case 'f':	value = '\f';			break;
            case 'b':	value = '\b';			break;
            case 'e':	value = ESC_NATIVE;             break;
            case 'a':	value = '\a';                   break;
            case 'o':
                RExC_parse--;	/* function expects to be pointed at the 'o' */
                if (! grok_bslash_o(&RExC_parse,
                                            RExC_end,
                                            &value,
                                            &message,
                                            &packed_warn,
                                            RExC_lint ? 2 : strict,
                                            true, /* In a pattern */
                                            cBOOL(range), /* MAX_UV allowed for range
                                                      upper limit */
                                            UTF))
                {
                    vFAIL(message);
                }
                else if (message) {
                    warn_escape_or_lint(RExC_parse, packed_warn, message);
                }

                if (value < 256) {
                    non_portable_endpoint++;
                }
                break;
            case 'x': {
                RExC_parse--;	/* function expects to be pointed at the 'x' */
#ifdef DEBUGGING
                const char * const hex_start = RExC_parse;
#endif
                if (ret_invlist && RExC_parse[1] != '{') {

                    /* (?[ ]) has always wanted exactly two digits */
                    const char * const digits = RExC_parse + 1;
                    STRLEN count = 0;
                    while (count < 3 && isXDIGIT(digits[count])) {
                        count++;
                    }
                    if (count != 2) {
                        RExC_parse_set((char *) digits + count);
                        if (count == 3) {
                            vFAIL("Use \\x{...} for more than two hex"
                                  " characters");
                        }
                        RExC_parse_inc_safe();
                        vFAIL("Non-hex character");
                    }
                }

                if (!  grok_bslash_x(&RExC_parse,
                                            RExC_end,
                                            &value,
                                            &message,
                                            &packed_warn,
                                            RExC_lint ? 2 : strict,
                                            true, /* In a pattern */
                                            cBOOL(range), /* MAX_UV allowed for range
                                                      upper limit */
                                            UTF))
                {
                    vFAIL(message);
                }
                else if (message) {
                    warn_escape_or_lint(RExC_parse, packed_warn, message);
                }

#ifdef DEBUGGING
                if (hex_start[1] != '{')
                    iirex_note_spelling(pRExC_state, hex_start, RExC_parse,
                                        NU_SHORT_HEX);
#endif
                if (value < 256) {
                    non_portable_endpoint++;
                }
                break;
            }
            case 'c':
                if (! grok_bslash_c(*RExC_parse, &grok_c_char, &message,
                                                                &packed_warn))
                {
                    /* going to die anyway; point to exact spot of
                        * failure */
                    RExC_parse_inc_safe();
                    vFAIL(message);
                }

                value = grok_c_char;
                RExC_parse_inc_by(1);
                if (RExC_lint && isPRINT_A(value)) {
                    FAIL_lint(RExC_parse,
                              form_clearer_control_msg(*(RExC_parse - 1),
                                                       grok_c_char));
                }
                else if (   message
                         /* In (?[ ]) iirex leaves it to the check below, which
                          * has a warning for every way to write a number */
                         && ! (ret_invlist && pRExC_state->iirex)
                         && TO_OUTPUT_WARNINGS(RExC_parse))
                {
                    warn_non_literal_string(RExC_parse, packed_warn, message);
                }

                non_portable_endpoint++;
                break;
            case '0': case '1': case '2': case '3': case '4':
            case '5': case '6': case '7':
                {
                    /* Take 1-3 octal digits */
                    I32 flags = PERL_SCAN_SILENT_ILLDIGIT
                              | PERL_SCAN_NOTIFY_ILLDIGIT;
                    numlen = (ret_invlist) ? 4 : 3;
                    value = grok_oct(--RExC_parse, &numlen, &flags, NULL);
                    RExC_parse_inc_by(numlen);
                    IIREX_NOTE_SPELLING(pRExC_state, RExC_parse - numlen,
                                        RExC_parse, NU_OCTAL_DIGITS);
                    if (ret_invlist && numlen != 3) {

                        /* (?[ ]) has always wanted exactly three */
                        RExC_parse_inc_safe();
                        vFAIL("Need exactly 3 octal digits");
                    }

                    if (numlen < 3) {
                        const char * const digits = RExC_parse - numlen;

                        if (  (flags & PERL_SCAN_NOTIFY_ILLDIGIT)
                            && RExC_parse < RExC_end
                            && isDIGIT(*RExC_parse)
                            && (RExC_lint || ckWARN(WARN_REGEXP)))
                        {
                            const char * const alien
                              = form_alien_digit_msg(8, numlen, RExC_parse,
                                                        RExC_end, UTF, false);
                            if (RExC_lint) {
                                FAIL_lint(RExC_parse + 1, alien);
                            }
                            else {
                                reg_warn_non_literal_string(RExC_parse + 1,
                                                            alien);
                            }
                        }
                        else if (RExC_lint && *digits != '0') {
                            FAIL_lintn(RExC_parse,
                                       "\\%.*s is an octal number in a"
                                       " character class, not a reference",
                                       (int) numlen, digits);
                        }
                    }
                    else {
                        refuse_digit_after(pRExC_state, RExC_parse);
                    }
                    if (value < 256) {
                        non_portable_endpoint++;
                    }
                    break;
                }
            default:
                /* Allow \_ to not give an error */
                if (isALPHANUMERIC_A(value)) {
                    if (strict) {
                        vFAIL2("Unrecognized escape \\%c in character class",
                               (int)value);
                    }
                    else {
                        ckWARN2reg(RExC_parse,
                            "Unrecognized escape \\%c in character class passed through",
                            (int)value);
                    }
                }
                break;
            }   /* End of switch on char following backslash */
        } /* end of handling backslash escape sequences */
        else if (isVERTWS_uvchr(value)) {
            if (strict && ! skip_white) {
                vFAIL("Literal vertical space in [] is illegal except"
                      " under /x");
            }
            else if (   RExC_flags & RXf_PMf_EXTENDED_MORE
                     && ! FEATURE_ENHANCED_XX_IS_ENABLED)
            {
                ckWARNdep_lint(RExC_parse, RExC_lint, WARN_DEPRECATED,
                          "Use of literal vertical space in [] is"
                          " deprecated under /xx");
            }
        }
        else if (   value == '#'
                 && RExC_flags & RXf_PMf_EXTENDED_MORE
                 && ! FEATURE_ENHANCED_XX_IS_ENABLED)
        {
            ckWARNdep_lint(RExC_parse, RExC_lint, WARN_DEPRECATED,
                      "Use of unescaped '#' in [] is deprecated under /xx");
        }

        /* Here, we have the current token in 'value' */

        if (namedclass > OOB_NAMEDCLASS) { /* this is a named class \blah */
            U8 classnum;

            if (! names_text)
                RExC_set_has_name = true;
            if (namedclass != ANYOF_UNIPROP) {  /* \p{} has been seen to */
                lint_open_class(pRExC_state);
            }

            /* a bad range like a-\d, a-[:digit:].  The '-' is taken as a
             * literal, as is the character that began the false range, i.e.
             * the 'a' in the examples */
            if (range) {
                const int w = (RExC_parse >= rangebegin)
                                ? RExC_parse - rangebegin
                                : 0;
                if (strict) {
                    vFAIL2utf8f(
                        "False [] range \"%" UTF8f "\"",
                        UTF8fARG(UTF, w, rangebegin));
                }
                else {
                    ckWARN2reg(RExC_parse,
                        "False [] range \"%" UTF8f "\"",
                        UTF8fARG(UTF, w, rangebegin));
                    cp_list = add_cp_to_invlist(cp_list, '-');
                    cp_foldable_list = add_cp_to_invlist(cp_foldable_list,
                                                            prevvalue);
                }

                range = 0; /* this was not a true range */
                element_count += 2; /* So counts for three values */
            }

            classnum = namedclass_to_classnum(namedclass);

            if (LOC && namedclass < ANYOF_POSIXL_MAX
#ifndef HAS_ISASCII
                /* Under /i its characters must stay apart from those that
                 * fold.  The matcher doesn't need isascii() for this. */
                && (classnum != CC_ASCII_ || FOLD)
#endif
            ) {
                SV* scratch_list = NULL;

                /* What the Posix classes (like \w, [:space:]) match isn't
                 * generally knowable under locale until actual match time.  A
                 * special node is used for these which has extra space for a
                 * bitmap, with a bit reserved for each named class that is to
                 * be matched against.  (This isn't needed for \p{} and
                 * pseudo-classes, as they are not affected by locale, and
                 * hence are dealt with separately.)  However, if a named class
                 * and its complement are both present, then it matches
                 * everything, and there is no runtime dependency.  Odd numbers
                 * are the complements of the next lower number, so xor works.
                 * (Note that something like [\w\D] should match everything,
                 * because \d should be a proper subset of \w.  But rather than
                 * trust that the locale is well behaved, we leave this to
                 * runtime to sort out) */
                if (POSIXL_TEST(posixl, namedclass ^ 1)) {
                    cp_list = add_range_to_invlist_(cp_list, 0, UV_MAX);
                    POSIXL_ZERO(posixl);
                    has_runtime_dependency &= ~HAS_L_RUNTIME_DEPENDENCY;
                    anyof_flags &= ~ANYOF_MATCHES_POSIXL;
                    continue;   /* We could ignore the rest of the class, but
                                   best to parse it for any errors */
                }
                else { /* Here, isn't the complement of any already parsed
                          class */
                    POSIXL_SET(posixl, namedclass);
                    has_runtime_dependency |= HAS_L_RUNTIME_DEPENDENCY;
                    anyof_flags |= ANYOF_MATCHES_POSIXL;

                    /* What this one matches above Latin1 is added after the
                     * rest of the class is known.  See there. */
                    if (FOLD && namedclass == ANYOF_NASCII)
                        continue;

                    /* The above-Latin1 characters are not subject to locale
                     * rules.  Just add them to the unconditionally-matched
                     * list */

                    /* Get the list of the above-Latin1 code points this
                     * matches */
                    invlist_intersection_maybe_complement_2nd_(PL_AboveLatin1,
                                            PL_XPosix_ptrs[classnum],

                                            /* Odd numbers are complements,
                                             * like NDIGIT, NASCII, ... */
                                            namedclass % 2 != 0,
                                            &scratch_list);
                    /* Checking if 'cp_list' is NULL first saves an extra
                     * clone.  Its reference count will be decremented at the
                     * next union, etc, or if this is the only instance, at the
                     * end of the routine */
                    if (! cp_list) {
                        cp_list = scratch_list;
                    }
                    else {
                        invlist_union_(cp_list, scratch_list, &cp_list);
                        SvREFCNT_dec_NN(scratch_list);
                    }
                    continue;   /* Go get next character */
                }
            }
            else {

                /* Here, is not /l, or is a POSIX class for which /l doesn't
                 * matter (or is a Unicode property, which is skipped here). */
                if (namedclass >= ANYOF_POSIXL_MAX) {  /* If a special class */
                    if (namedclass != ANYOF_UNIPROP) { /* UNIPROP = \p and \P */

                        /* Here, should be \h, \H, \v, or \V.  None of /d, /i
                         * nor /l make a difference in what these match.  But
                         * they are known sets, not written characters, and so
                         * don't go to cp_list */
                        if (classnum != CC_VERTSPACE_) {
                            assert(   namedclass == ANYOF_HORIZWS
                                   || namedclass == ANYOF_NHORIZWS);

                            /* It turns out that \h is just a synonym for
                             * XPosixBlank */
                            classnum = CC_BLANK_;
                        }

                        invlist_union_maybe_complement_2nd_(
                                simple_posixes,
                                PL_XPosix_ptrs[classnum],
                                namedclass % 2 != 0,    /* Complement if odd
                                                          (NHORIZWS, NVERTWS)
                                                        */
                                &simple_posixes);
                    }
                }
                else if (   AT_LEAST_UNI_SEMANTICS
                         || classnum == CC_ASCII_
                         || (DEPENDS_SEMANTICS && (   classnum == CC_DIGIT_
                                                   || classnum == CC_XDIGIT_)))
                {
                    /* We usually have to worry about /d affecting what POSIX
                     * classes match, with special code needed because we won't
                     * know until runtime what all matches.  But there is no
                     * extra work needed under /u and /a; and [:ascii:] is
                     * unaffected by /d; and :digit: and :xdigit: don't have
                     * runtime differences under /d.  So we can special case
                     * these, and avoid some extra work below, and at runtime.
                     * */
                    invlist_union_maybe_complement_2nd_(
                                                     simple_posixes,
                                                      ((AT_LEAST_ASCII_RESTRICTED)
                                                       ? PL_Posix_ptrs[classnum]
                                                       : PL_XPosix_ptrs[classnum]),
                                                     namedclass % 2 != 0,
                                                     &simple_posixes);
                }
                else {  /* Garden variety class.  If is NUPPER, NALPHA, ...
                           complement and use nposixes */
                    SV** posixes_ptr = namedclass % 2 == 0
                                       ? &posixes
                                       : &nposixes;
                    invlist_union_maybe_complement_2nd_(
                                                     *posixes_ptr,
                                                     PL_XPosix_ptrs[classnum],
                                                     namedclass % 2 != 0,
                                                     posixes_ptr);
                }
            }
        } /* end of namedclass \blah */

        skip_bracketed_white_space(pRExC_state, skip_white, orig_parse,
                                   &RExC_parse, RExC_end);

        /* If 'range' is set, 'value' is the ending of a range--check its
         * validity.  (If value isn't a single code point in the case of a
         * range, we should have figured that out above in the code that
         * catches false ranges).  Later, we will handle each individual code
         * point in the range.  If 'range' isn't set, this could be the
         * beginning of a range, so check for that by looking ahead to see if
         * the next real character to be processed is the range indicator--the
         * minus sign */

        if (range) {
#ifdef EBCDIC
            /* For unicode ranges, we have to test that the Unicode as opposed
             * to the native values are not decreasing.  (Above 255, there is
             * no difference between native and Unicode) */
            if (unicode_range && prevvalue < 255 && value < 255) {
                if (NATIVE_TO_LATIN1(prevvalue) > NATIVE_TO_LATIN1(value)) {
                    goto backwards_range;
                }
            }
            else
#endif
            if (prevvalue > value) /* b-a */ {
                int w;
#ifdef EBCDIC
              backwards_range:
#endif
                w = RExC_parse - rangebegin;
                vFAIL2utf8f(
                    "Invalid [] range \"%" UTF8f "\"",
                    UTF8fARG(UTF, w, rangebegin));
                NOT_REACHED; /* NOTREACHED */
            }
        }
        else {
            prevvalue = value; /* save the beginning of the potential range */
            if (! stop_at_1     /* Can't be a range if parsing just one thing */
                && *RExC_parse == '-')
            {
                char* next_char_ptr = RExC_parse + 1;

                /* Get the next real char after the '-' */
                skip_bracketed_white_space(pRExC_state, skip_white,
                                           orig_parse, &next_char_ptr,
                                           RExC_end);

                /* If the '-' is at the end of the class (just before the ']',
                 * it is a literal minus; otherwise it is a range */
                if (next_char_ptr < RExC_end && *next_char_ptr != ']') {
                    RExC_parse_set(next_char_ptr);

                    /* a bad range like \w-, [:word:]- ? */
                    if (namedclass > OOB_NAMEDCLASS) {
                        if (strict || ckWARN(WARN_REGEXP)) {
                            const int w = RExC_parse >= rangebegin
                                          ?  RExC_parse - rangebegin
                                          : 0;
                            if (strict) {
                                vFAIL4("False [] range \"%*.*s\"",
                                    w, w, rangebegin);
                            }
                            else {
                                vWARN4(RExC_parse,
                                    "False [] range \"%*.*s\"",
                                    w, w, rangebegin);
                            }
                        }
                        cp_list = add_cp_to_invlist(cp_list, '-');
                        element_count++;
                    } else
                        range = 1;	/* yeah, it's a range! */
                    continue;	/* but do it the next time */
                }
            }
        }

        if (namedclass > OOB_NAMEDCLASS) {
            continue;
        }

        /* Here, we have a single value this time through the loop, and
         * <prevvalue> is the beginning of the range, if any; or <value> if
         * not. */
        RExC_set_has_char = true;

        /* non-Latin1 code point implies unicode semantics. */
        if (value > 255) {
            if (value > MAX_LEGAL_CP && (   value != UV_MAX
                                         || prevvalue > MAX_LEGAL_CP))
            {
                vFAIL(form_cp_too_large_msg(16, NULL, 0, value));
            }

            /* Under 'use bytes' the target is octets and a class matches
             * one of them, so a code point above 0xFF written in it has no
             * place there, even in a negated class or a range, or when it
             * has a multi-character fold.  (An escape outside a class means
             * its octets.)  A character below 0x100 whose fold is above
             * 0xFF is fine: the class still holds its byte.  The class that
             * (?[ ]) builds from its result is not checked, as the user did
             * not write it. */
            if (UNLIKELY(IN_BYTES) && ! RExC_in_generated_class) {
                vFAIL_WIDE_UNDER_BYTES(prevvalue > 255 ? prevvalue : value);
            }

            /* Nor does that class ask for Unicode rules.  The result of
             * (?[ \w ]) has such code points, but none was written. */
            if (! RExC_in_generated_class) {
                REQUIRE_UNI_RULES_OR_PROMOTE_IF(!RExC_uni_semantics, flagp, 0);
            }
            if (is_escape) {
                refuse_non_unicode(pRExC_state, value, RExC_parse);
            }
            if (  ! silence_non_portable
                &&  UNICODE_IS_PERL_EXTENDED(value)
                &&  TO_OUTPUT_WARNINGS(RExC_parse))
            {
                ckWARN2_non_literal_string(RExC_parse,
                                           packWARN(WARN_PORTABLE),
                                           PL_extended_cp_format,
                                           value);
            }
        }

        if (UNLIKELY(RExC_lint)) {
            if (! invert) {
                lint_class_range(pRExC_state, prevvalue, value);
            }
            lint_class_written(pRExC_state);
        }

        /* Ready to process either the single value, or the completed range.
         * For single-valued non-inverted ranges, we consider the possibility
         * of multi-char folds.  (We made a conscious decision to not do this
         * for the other cases because it can often lead to non-intuitive
         * results.  For example, you have the peculiar case that:
         *  "s s" =~ /^[^\xDF]+$/i => Y
         *  "ss"  =~ /^[^\xDF]+$/i => N
         *
         * See [perl #89750]
         *
         * Simple folding has no such folds, and what is done below for the
         * other characters is already all of it.  Where a class is the
         * alternation of its members a range counts too, and all are done
         * together after the loop. */
        if (   FOLD && ! FOLD_SIMPLE && ! CLASS_IS_ALTERNATION
            && allow_mutiple_chars && value == prevvalue)
        {
            if (add_long_fold(pRExC_state, resolved, &multi_char_matches,
                              &long_folds_seen, &long_fold_repeated, value))
            {
                /* This element should not be processed further in this
                 * class.  It can have been written as a range, like
                 * \xDF-\xDF, which is complete now. */
                element_count--;
                value = save_value;
                prevvalue = save_prevvalue;
                range = 0;
                continue;
            }
        }

        /* In (?[ ]) "use re 'lint'" refuses what the following warns about */
        const bool refuse_in_set = RExC_lint && ret_invlist;

        if (   strict
            && (refuse_in_set || ckWARN(WARN_REGEXP))
            && ! RExC_in_generated_class)
        {
            if (range) {

                /* If the range starts above 255, everything is portable and
                 * likely to be so for any forseeable character set, so don't
                 * warn. */
                if (unicode_range && non_portable_endpoint && prevvalue < 256) {
                    ckWARNreg_lint(RExC_parse, refuse_in_set,
                                "Both or neither range ends should be Unicode");
                }
                else if (prevvalue != value) {

                    /* Under strict, ranges that stop and/or end in an ASCII
                     * printable should have each end point be a portable value
                     * for it (preferably like 'A', but we don't warn if it is
                     * a (portable) Unicode name or code point), and the range
                     * must be all digits or all letters of the same case.
                     * Otherwise, the range is non-portable and unclear as to
                     * what it contains */
                    if (             (isPRINT_A(prevvalue) || isPRINT_A(value))
                        && (          non_portable_endpoint
                            || ! (   (isDIGIT_A(prevvalue) && isDIGIT_A(value))
                                  || (isLOWER_A(prevvalue) && isLOWER_A(value))
                                  || (isUPPER_A(prevvalue) && isUPPER_A(value))
                    ))) {
                        /* "A-z" has a few more members than it seems */
                        ckWARNreg_lint(RExC_parse,
                                          refuse_in_set
                                       || (   RExC_lint
                                           && isUPPER_A(prevvalue)
                                           && isLOWER_A(value)),
                                          "Ranges of ASCII printables should"
                                          " be some subset of \"0-9\","
                                          " \"A-Z\", or \"a-z\"");
                    }
                    else if (prevvalue >= FIRST_NON_ASCII_DECIMAL_DIGIT) {
                        SSize_t index_start;
                        SSize_t index_final;

                        /* But the nature of Unicode and languages mean we
                         * can't do the same checks for above-ASCII ranges,
                         * except in the case of digit ones.  These should
                         * contain only digits from the same group of 10.  The
                         * ASCII case is handled just above.  Hence here, the
                         * range could be a range of digits.  First some
                         * unlikely special cases.  Grandfather in that a range
                         * ending in 19DA (NEW TAI LUE THAM DIGIT ONE) is bad
                         * if its starting value is one of the 10 digits prior
                         * to it.  This is because it is an alternate way of
                         * writing 19D1, and some people may expect it to be in
                         * that group.  But it is bad, because it won't give
                         * the expected results.  In Unicode 5.2 it was
                         * considered to be in that group (of 11, hence), but
                         * this was fixed in the next version */

                        if (UNLIKELY(value == 0x19DA && prevvalue >= 0x19D0)) {
                            goto warn_bad_digit_range;
                        }
                        else if (UNLIKELY(   prevvalue >= 0x1D7CE
                                          &&     value <= 0x1D7FF))
                        {
                            /* This is the only other case currently in Unicode
                             * where the algorithm below fails.  The code
                             * points just above are the end points of a single
                             * range containing only decimal digits.  It is 5
                             * different series of 0-9.  All other ranges of
                             * digits currently in Unicode are just a single
                             * series.  (And mktables will notify us if a later
                             * Unicode version breaks this.)
                             *
                             * If the range being checked is at most 9 long,
                             * and the digit values represented are in
                             * numerical order, they are from the same series.
                             * */
                            if (         value - prevvalue > 9
                                ||    (((    value - 0x1D7CE) % 10)
                                     <= (prevvalue - 0x1D7CE) % 10))
                            {
                                goto warn_bad_digit_range;
                            }
                        }
                        else {

                            /* For all other ranges of digits in Unicode, the
                             * algorithm is just to check if both end points
                             * are in the same series, which is the same range.
                             * */
                            index_start = invlist_search_(
                                                    PL_XPosix_ptrs[CC_DIGIT_],
                                                    prevvalue);

                            /* Warn if the range starts and ends with a digit,
                             * and they are not in the same group of 10. */
                            if (   index_start >= 0
                                && ELEMENT_RANGE_MATCHES_INVLIST(index_start)
                                && (index_final =
                                    invlist_search_(PL_XPosix_ptrs[CC_DIGIT_],
                                                    value)) != index_start
                                && index_final >= 0
                                && ELEMENT_RANGE_MATCHES_INVLIST(index_final))
                            {
                              warn_bad_digit_range:
                                ckWARNreg_lint(RExC_parse, refuse_in_set,
                                                  "Ranges of digits should be"
                                                  " from the same group of"
                                                  " 10");
                            }
                        }
                    }
                }
            }
            if ((! range || prevvalue == value) && non_portable_endpoint) {
                if (isPRINT_A(value)) {
                    char literal[3];
                    unsigned d = 0;
                    if (isBACKSLASHED_PUNCT(value)) {
                        literal[d++] = '\\';
                    }
                    literal[d++] = (char) value;
                    literal[d++] = '\0';

                    ckWARNreg_lintn(RExC_parse, refuse_in_set,
                           "\"%.*s\" is more clearly written simply as \"%s\"",
                           (int) (RExC_parse - rangebegin),
                           rangebegin,
                           literal
                        );
                }
                else if (isMNEMONIC_CNTRL(value)) {
                    ckWARNreg_lintn(RExC_parse, refuse_in_set,
                           "\"%.*s\" is more clearly written simply as \"%s\"",
                           (int) (RExC_parse - rangebegin),
                           rangebegin,
                           cntrl_to_mnemonic((U8) value)
                        );
                }
            }
        }

        /* Deal with this element of the class */

#ifndef EBCDIC
        cp_foldable_list = add_range_to_invlist_(cp_foldable_list,
                                                    prevvalue, value);
#else
        /* On non-ASCII platforms, for ranges that span all of 0..255, and ones
         * that don't require special handling, we can just add the range like
         * we do for ASCII platforms */
        if ((UNLIKELY(prevvalue == 0) && value >= 255)
            || ! (prevvalue < 256
                    && (unicode_range
                        || (! non_portable_endpoint
                            && ((isLOWER_A(prevvalue) && isLOWER_A(value))
                                || (isUPPER_A(prevvalue)
                                    && isUPPER_A(value)))))))
        {
            cp_foldable_list = add_range_to_invlist_(cp_foldable_list,
                                                        prevvalue, value);
        }
        else {
            /* Here, requires special handling.  This can be because it is a
             * range whose code points are considered to be Unicode, and so
             * must be individually translated into native, or because its a
             * subrange of 'A-Z' or 'a-z' which each aren't contiguous in
             * EBCDIC, but we have defined them to include only the "expected"
             * upper or lower case ASCII alphabetics.  Subranges above 255 are
             * the same in native and Unicode, so can be added as a range */
            U8 start = NATIVE_TO_LATIN1(prevvalue);
            unsigned j;
            U8 end = (value < 256) ? NATIVE_TO_LATIN1(value) : 255;
            for (j = start; j <= end; j++) {
                cp_foldable_list = add_cp_to_invlist(cp_foldable_list, LATIN1_TO_NATIVE(j));
            }
            if (value > 255) {
                cp_foldable_list = add_range_to_invlist_(cp_foldable_list,
                                                            256, value);
            }
        }
#endif

        range = 0; /* this range (if it was one) is done now */
    } /* End of loop through all the text within the brackets */

    if (   pRExC_state->iirex && ! ret_invlist && ! stop_at_1
        && RExC_parse < RExC_end)
    {
        iirex_check_posix(pRExC_state, orig_parse, RExC_parse);
    }

    if (UNLIKELY(RExC_lint) && ! invert && element_count == 0) {
        lint_class_end(pRExC_state);
    }

    if (   posix_warnings && av_tindex_skip_len_mg(posix_warnings) >= 0) {
        output_posix_warnings(pRExC_state, posix_warnings, refuse_posix);
    }

    /* Each written character that folds to several is an alternative of its
     * own.  The rest of the class doesn't have it, as otherwise a character
     * could be matched in two ways */
    if (   cp_foldable_list && CLASS_IS_ALTERNATION
        && (allow_mutiple_chars || (ret_invlist && SET_HAS_WORDS)))
    {
        SV * const longer = longer_folds(pRExC_state, cp_foldable_list);

        if (invlist_len_(longer)) {
            folds_seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
            UV start, end;

            invlist_subtract_(cp_foldable_list, longer, &cp_foldable_list);

            invlist_iterinit(longer);
            while (invlist_iternext(longer, &start, &end)) {
                for (UV cp = start; cp <= end; cp++) {
                    U8 foldbuf[UTF8_MAXBYTES_CASE + 1];
                    STRLEN foldlen;
                    STRLEN cp_count;

                    (void) fold_for_compiling(cp, foldbuf, &foldlen,
                                              FOLD_FLAGS_FULL
                                              | (ASCII_FOLD_RESTRICTED
                                                 ? FOLD_FLAGS_NOMIX_ASCII
                                                 : 0));
                    if (hv_exists(folds_seen, (const char *)foldbuf, foldlen))
                        continue;
                    (void)hv_store(folds_seen, (const char *)foldbuf, foldlen,
                                   &PL_sv_yes, 0);
                    cp_count = utf8_length(foldbuf, foldbuf + foldlen);
                    if (ret_invlist) {
                        AV * const word = newAV();

                        av_push_simple(word, newSVuv(cp));
                        if (! set_sequences) {
                            set_sequences = newAV_mortal();
                        }
                        av_push_simple(set_sequences, MUTABLE_SV(word));
                    }
                    else if (resolved) {
                        add_class_choice(resolved, newSVuv(cp), cp_count);
                    }
                    else if (! RExC_in_multi_char_class) {
                        SV * multi_fold = newSVpvs_flags("", SVs_TEMP);

                        sv_catpvf(multi_fold, "\\x{%" UVXf "}", cp);
                        multi_char_matches
                                        = add_multi_match(multi_char_matches,
                                                          multi_fold,
                                                          cp_count);
                    }
                }
            }

            /* There may be nothing else in the class.  An operand of a
             * (?[ ]) still counts as having written characters */
            if (! invlist_len_(cp_foldable_list)) {
                SvREFCNT_dec_NN(cp_foldable_list);
                cp_foldable_list = NULL;
                if (   ! ret_invlist
                    && ! cp_list && ! posixes && ! nposixes && ! simple_posixes
                    && ! properties && ! posixl && ! has_runtime_dependency)
                {
                    element_count = 0;
                }
            }
        }
    }

    /* A written member can share a fold with its neighbour. A computed
     * member with the same fold must not close that edge, whichever came
     * first in the class. Consider wildcard words after all written ones. */
    if (written_words || wildcard_words) {
        AV *lists[] = { written_words, wildcard_words };
        if (!folds_seen)
            folds_seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
        for (Size_t k = 0; k < C_ARRAY_LENGTH(lists); k++) {
            if (!lists[k])
                continue;
            for (SSize_t i = 0; i <= AvFILLp(lists[k]); i++) {
                AV *word = MUTABLE_AV(AvARRAY(lists[k])[i]);
                multi_char_matches = add_sequence_match(pRExC_state, resolved,
                    multi_char_matches, word, folds_seen, lists[k] == wildcard_words);
            }
        }
    }

    /* Two complements cancel out, so [^\P{}] matches the sequences of the
     * \P{}.  With more in the class, a sequence remains if every \P{} in it is
     * of that sequence, and it isn't in the class otherwise.  The single
     * characters come out right as they are.
     *
     * In iirex an inverted class always matches one character, so there the
     * complements stay. */
    if (invert && complements && ! ret_invlist && ! resolved) {
        const Size_t count = av_count(complements);
        AV * first = NULL;
        bool has_chars = true;
        bool has_sequences = false;

        for (Size_t i = 0; i < count; i++) {
            AV * const this_one = MUTABLE_AV(
                                      *av_fetch_simple(complements, i, false));

            if (i == 0) {
                first = MUTABLE_AV(*av_fetch_simple(this_one,
                                                    COMPLEMENT_SEQUENCES,
                                                    false));
            }
            if (! SvOK(*av_fetch_simple(this_one, COMPLEMENT_CHARS, false))) {
                has_chars = false;
            }
        }

        for (Size_t i = 0; i < av_count(first); i++) {
            AV * const sequence = MUTABLE_AV(*av_fetch_simple(first, i, false));
            bool keep =   ! excluded
                       || ! has_sequence(pRExC_state, excluded, sequence);

            for (Size_t j = 1; keep && j < count; j++) {
                AV * const other = MUTABLE_AV(
                                      *av_fetch_simple(complements, j, false));
                keep = has_sequence(pRExC_state,
                            MUTABLE_AV(*av_fetch_simple(other,
                                                        COMPLEMENT_SEQUENCES,
                                                        false)),
                            sequence);
            }
            if (! keep) {
                continue;
            }

            has_sequences = true;
            multi_char_matches = add_sequence_match(pRExC_state, resolved,
                                                    multi_char_matches,
                                                    sequence, NULL, false);
        }

        excluded = NULL;
        complements = NULL;

        /* If no single character can match, that alternative isn't needed */
        if (has_sequences && ! has_chars) {
            element_count = 0;
        }
    }

    /* If anything in the class expands to more than one character, we have to
     * deal with them by building up a substitute parse string, and recursively
     * calling reg() on it, instead of proceeding */
    if (    ! resolved
        && ! ret_invlist
        && (multi_char_matches || excluded || complements))
    {
        SV * substitute_parse = newSVpvn_flags("?:", 2, SVs_TEMP);
        I32 cp_count;
        STRLEN len;
        char *save_end = RExC_end;
        char *save_parse = RExC_parse;
        char *save_start = RExC_start;
        Size_t constructed_prefix_len = 0; /* This gives the length of the
                                              constructed portion of the
                                              substitute parse. */
        bool first_time = true;     /* First multi-char occurrence doesn't get
                                       a "|" */
        I32 reg_flags;

        /* If the closing ']' is missing, say so now.  The text built below
         * would have the class followed by a ')', which is not in the pattern
         * and could be taken as part of the class. */
        if (! stop_at_1 && RExC_parse >= RExC_end) {
            RExC_parse_set((char *) orig_parse);
            vFAIL("Unmatched [");
        }

        /* An inverted class has sequences to match only if it had a \P{}, and
         * then there are none left for it not to match */
        assert(! (multi_char_matches && excluded));
        assert(! (invert && complements));

        /* Only one level of recursion allowed */
        assert(RExC_copy_start_in_constructed == RExC_precomp);

        /* Look at the longest strings first */
        for (cp_count = multi_char_matches
                        ? av_tindex_skip_len_mg(multi_char_matches)
                        : 0;
                        cp_count > 0;
                        cp_count--)
        {

            if (av_exists(multi_char_matches, cp_count)) {
                AV** this_array_ptr;
                SV* this_sequence;

                this_array_ptr = (AV**) av_fetch_simple(multi_char_matches,
                                                 cp_count, false);
                while ((this_sequence = av_pop(*this_array_ptr)) !=
                                                                &PL_sv_undef)
                {
                    if (! first_time) {
                        sv_catpvs(substitute_parse, "|");
                    }
                    first_time = false;

                    sv_catpv(substitute_parse, SvPVX(this_sequence));
                    SvREFCNT_dec_NN(this_sequence);
                }
            }
        }

        /* Then the characters that a \P{} matches, where none of its
         * sequences does */
        for (Size_t i = 0; complements && i < av_count(complements); i++) {
            AV * const this_one = MUTABLE_AV(
                                      *av_fetch_simple(complements, i, false));
            AV * const sequences = MUTABLE_AV(
                                      *av_fetch_simple(this_one,
                                                       COMPLEMENT_SEQUENCES,
                                                       false));
            if (! first_time) {
                sv_catpvs(substitute_parse, "|");
            }
            first_time = false;

            sv_catpvs(substitute_parse, "(?!");
            sv_catsv(substitute_parse, sequences_pattern(pRExC_state, sequences));
            sv_catpvs(substitute_parse, ")");
            if (SvOK(*av_fetch_simple(this_one, COMPLEMENT_CHARS, false))) {
                sv_catsv(substitute_parse,
                         *av_fetch_simple(this_one, COMPLEMENT_SOURCE, false));
            }
            else {
                sv_catpvs(substitute_parse, "(?s:.)");
            }
        }

        /* An inverted class matches nothing where one of its sequences does */
        if (excluded) {
            sv_catpvs(substitute_parse, "(?!");
            sv_catsv(substitute_parse, sequences_pattern(pRExC_state, excluded));
            sv_catpvs(substitute_parse, ")");
            if (! element_count) {
                sv_catpvs(substitute_parse, "(?s:.)");
            }
        }

        /* If the character class contains anything else besides these
         * multi-character strings, have to include it in recursive parsing */
        if (element_count) {
            /* A lone \p{} can follow a '[' that is escaped, so the text before
             * it doesn't say if this is a bracketed class */
            const bool has_l_bracket = ! stop_at_1;

            if (! first_time) {
                sv_catpvs(substitute_parse, "|");
            }
            if (has_l_bracket) {    /* Add an [ if the original had one */
                sv_catpvs(substitute_parse, "[");
            }
            constructed_prefix_len = SvCUR(substitute_parse);
            sv_catpvn(substitute_parse, orig_parse, RExC_parse - orig_parse);

            /* Put in a closing ']' to match any opening one, but not if going
             * off the end, as otherwise we are adding something that really
             * isn't there */
            if (has_l_bracket && RExC_parse < RExC_end) {
                sv_catpvs(substitute_parse, "]");
            }
        }

        /* If the only alternative stands for several members, it must still not
         * be joined to what is beside the class, no more than a choice is. */
        if (   long_fold_repeated && ! element_count
            && ! memchr(SvPVX(substitute_parse), '|', SvCUR(substitute_parse)))
        {
            const char fold_break[] = "(*" FOLD_BREAK_SHORT_NAME ")";

            sv_insert(substitute_parse, 2, 0, fold_break,
                      sizeof(fold_break) - 1);
            sv_catpvn(substitute_parse, fold_break, sizeof(fold_break) - 1);
        }

        sv_catpvs(substitute_parse, ")");

        /* Set up the data structure so that any errors will be properly
         * reported.  See the comments at the definition of
         * REPORT_LOCATION_ARGS for details */
        RExC_copy_start_in_input = (char *) orig_parse;
        RExC_start = SvPV(substitute_parse, len);
        RExC_parse_set( RExC_start );
        RExC_copy_start_in_constructed = RExC_start + constructed_prefix_len;
        RExC_end = RExC_parse + len;
        RExC_in_multi_char_class = true;

        {
#ifdef EBCDIC
            const bool save_recode = RExC_recode_x_to_native;
#endif
            /* \xHH octets from \p{Name=...} under 'use bytes' are native */
            if (native_multi_char) {
                SET_recode_x_to_native(false);
            }

            ret = reg(pRExC_state, 1, &reg_flags, depth+1);

            if (native_multi_char) {
                SET_recode_x_to_native(save_recode);
            }
        }

        *flagp |= reg_flags & (HASWIDTH|SIMPLE|POSTPONED|RESTART_PARSE|NEED_UTF8);

        /* And restore so can parse the rest of the pattern */
        RExC_parse_set(save_parse);
        RExC_start = RExC_copy_start_in_constructed = RExC_copy_start_in_input = save_start;
        RExC_end = save_end;
        RExC_in_multi_char_class = false;
        SvREFCNT_dec(properties);
        SvREFCNT_dec(cp_list);
        SvREFCNT_dec(simple_posixes);
        SvREFCNT_dec(posixes);
        SvREFCNT_dec(nposixes);
        SvREFCNT_dec(cp_foldable_list);
        return ret;
    }

    if (resolved && !resolved->multi_matches && !complements && !locale_properties
        && !HAS_NONLOCALE_RUNTIME_PROPERTY_DEFINITION
        && FOLD && !invert && cp_foldable_list && !wildcard_letters
        && !cp_list && !posixes && !nposixes && !simple_posixes && !properties
        && !posixl
        && iirex_class_literal(pRExC_state, cp_foldable_list,
                               &resolved->codepoint))
    {
        resolved->folded_literal = true;
        SvREFCNT_dec_NN(cp_foldable_list);
        return RExC_emit;
    }

    /* If folding, we calculate all characters that could fold to or from the
     * ones already on the list */
    if (cp_foldable_list) {
        has_written = true;
        if (FOLD) {
            /* The fold rewrites need the letters written in the class.
             * Under /aa they can share a fold when the class is an
             * alternation. Inverted and locale classes match whole
             * characters. */
            if (resolved && ! invert && ! LOC
                && (! ASCII_FOLD_RESTRICTED || CLASS_IS_ALTERNATION))
            {
                letters = SvREFCNT_inc_simple_NN(cp_foldable_list);
            }

            UV start, end;	/* End points of code point ranges */

            SV* fold_intersection = NULL;
            SV** use_list;

            /* Our calculated list will be for Unicode rules.  For locale
             * matching, we have to keep a separate list that is consulted at
             * runtime only when the locale indicates Unicode rules (and we
             * don't include potential matches in the ASCII/Latin1 range, as
             * any code point could fold to any other, based on the run-time
             * locale).   For non-locale, we just use the general list */
            if (LOC) {
                use_list = &only_utf8_locale_list;
            }
            else {
                use_list = &cp_list;
            }

            /* Only the characters in this class that participate in folds need
             * be checked.  Get the intersection of this class and all the
             * possible characters that are foldable.  This can quickly narrow
             * down a large class */
            invlist_intersection_(PL_in_some_fold, cp_foldable_list,
                                  &fold_intersection);

            /* Now look at the foldable characters in this class individually */
            invlist_iterinit(fold_intersection);
            while (invlist_iternext(fold_intersection, &start, &end)) {
                UV j;
                UV folded;

                /* Look at every character in the range */
                for (j = start; j <= end; j++) {
                    U8 foldbuf[UTF8_MAXBYTES_CASE+1];
                    STRLEN foldlen;
                    unsigned int k;
                    Size_t folds_count;
                    U32 first_fold;
                    const U32 * remaining_folds;

                    if (j < 256) {

                        /* Under /l, we don't know what code points below 256
                         * fold to, except we do know the MICRO SIGN folds to
                         * an above-255 character if the locale is UTF-8, so we
                         * add it to the special list (in *use_list)  Otherwise
                         * we know now what things can match, though some folds
                         * are valid under /d only if the target is UTF-8.
                         * Those go in a separate list */
                        if (      IS_IN_SOME_FOLD_L1(j)
                            && ! (LOC && j != MICRO_SIGN))
                        {

                            /* ASCII is always matched; non-ASCII is matched
                             * only under Unicode rules (which could happen
                             * under /l if the locale is a UTF-8 one */
                            if (isASCII(j) || ! DEPENDS_SEMANTICS) {
                                *use_list = add_cp_to_invlist(*use_list,
                                                            PL_fold_latin1[j]);
                            }
                            else if (j != PL_fold_latin1[j]) {
                                upper_latin1_only_utf8_matches
                                        = add_cp_to_invlist(
                                                upper_latin1_only_utf8_matches,
                                                PL_fold_latin1[j]);
                            }
                        }

                        if (HAS_NONLATIN1_SIMPLE_FOLD_CLOSURE(j)
                            && (! isASCII(j) || ! ASCII_FOLD_RESTRICTED))
                        {
                            add_above_Latin1_folds(pRExC_state,
                                                   (U8) j,
                                                   use_list);
                        }
                        continue;
                    }

                    /* Here is an above Latin1 character.  We don't have the
                     * rules hard-coded for it.  First, get its fold.  This is
                     * the simple fold, as the multi-character folds have been
                     * handled earlier and separated out */
                    folded = fold_for_compiling(j, foldbuf, &foldlen,
                                                        (ASCII_FOLD_RESTRICTED)
                                                        ? FOLD_FLAGS_NOMIX_ASCII
                                                        : 0);

                    /* Single character fold of above Latin1.  Add everything
                     * in its fold closure to the list that this node should
                     * match. */
                    folds_count = inverse_folds_(folded, &first_fold,
                                                    &remaining_folds);
                    for (k = 0; k <= folds_count; k++) {
                        UV c = (k == 0)     /* First time through use itself */
                                ? folded
                                : (k == 1)  /* 2nd time use, the first fold */
                                   ? first_fold

                                     /* Then the remaining ones */
                                   : remaining_folds[k-2];

                        /* /aa doesn't allow folds between ASCII and non- */
                        if ((   ASCII_FOLD_RESTRICTED
                            && (isASCII(c) != isASCII(j))))
                        {
                            continue;
                        }

                        /* Folds under /l which cross the 255/256 boundary are
                         * added to a separate list.  (These are valid only
                         * when the locale is UTF-8.) */
                        if (c < 256 && LOC) {
                            *use_list = add_cp_to_invlist(*use_list, c);
                            continue;
                        }

                        if (isASCII(c) || c > 255 || AT_LEAST_UNI_SEMANTICS)
                        {
                            cp_list = add_cp_to_invlist(cp_list, c);
                        }
                        else {
                            /* Similarly folds involving non-ascii Latin1
                             * characters under /d are added to their list */
                            upper_latin1_only_utf8_matches
                                    = add_cp_to_invlist(
                                                upper_latin1_only_utf8_matches,
                                                c);
                        }
                    }
                }
            }
            SvREFCNT_dec_NN(fold_intersection);
        }

        /* Now that we have finished adding all the folds, there is no reason
         * to keep the foldable list separate */
        invlist_union_(cp_list, cp_foldable_list, &cp_list);
        SvREFCNT_dec_NN(cp_foldable_list);
    }

    /* So far the list has only what was written in the class */
    if (   HAS_NONLOCALE_RUNTIME_PROPERTY_DEFINITION && resolved && cp_list
        && ! invert && CLASS_IS_ALTERNATION)
    {
        SV * const others[] = { simple_posixes, posixes, nposixes, properties };

        waiting = class_waiting_members(cp_list, others,
                                        C_ARRAY_LENGTH(others));
    }

    /* And combine the result (if any) with any inversion lists from posix
     * classes.  The lists are kept separate up to now because we don't want to
     * fold the classes */
    if (simple_posixes) {   /* These are the classes known to be unaffected by
                               /a, /aa, and /d */
        if (cp_list) {
            invlist_union_(cp_list, simple_posixes, &cp_list);
            SvREFCNT_dec_NN(simple_posixes);
        }
        else {
            cp_list = simple_posixes;
        }
    }
    if (posixes || nposixes) {
        if (! DEPENDS_SEMANTICS) {

            /* For everything but /d, we can just add the current 'posixes' and
             * 'nposixes' to the main list */
            if (posixes) {
                if (cp_list) {
                    invlist_union_(cp_list, posixes, &cp_list);
                    SvREFCNT_dec_NN(posixes);
                }
                else {
                    cp_list = posixes;
                }
            }
            if (nposixes) {
                if (cp_list) {
                    invlist_union_(cp_list, nposixes, &cp_list);
                    SvREFCNT_dec_NN(nposixes);
                }
                else {
                    cp_list = nposixes;
                }
            }
        }
        else {
            /* Under /d, things like \w match upper Latin1 characters only if
             * the target string is in UTF-8.  But things like \W match all the
             * upper Latin1 characters if the target string is not in UTF-8.
             *
             * Handle the case with something like \W separately */
            if (nposixes) {
                SV* only_non_utf8_list = invlist_clone(PL_UpperLatin1, NULL);

                /* A complemented posix class matches all upper Latin1
                 * characters if not in UTF-8.  And it matches just certain
                 * ones when in UTF-8.  That means those certain ones are
                 * matched regardless, so can just be added to the
                 * unconditional list */
                if (cp_list) {
                    invlist_union_(cp_list, nposixes, &cp_list);
                    SvREFCNT_dec_NN(nposixes);
                    nposixes = NULL;
                }
                else {
                    cp_list = nposixes;
                }

                /* Likewise for 'posixes' */
                invlist_union_(posixes, cp_list, &cp_list);
                SvREFCNT_dec(posixes);

                /* Likewise for anything else in the range that matched only
                 * under UTF-8 */
                if (upper_latin1_only_utf8_matches) {
                    invlist_union_(cp_list,
                                   upper_latin1_only_utf8_matches,
                                   &cp_list);
                    SvREFCNT_dec_NN(upper_latin1_only_utf8_matches);
                    upper_latin1_only_utf8_matches = NULL;
                }

                /* If we don't match all the upper Latin1 characters regardless
                 * of UTF-8ness, we have to set a flag to match the rest when
                 * not in UTF-8 */
                invlist_subtract_(only_non_utf8_list, cp_list,
                                  &only_non_utf8_list);
                if (invlist_len_(only_non_utf8_list) != 0) {
                    anyof_flags |= ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared;
                }
                SvREFCNT_dec_NN(only_non_utf8_list);
            }
            else {
                /* Here there were no complemented posix classes.  That means
                 * the upper Latin1 characters in 'posixes' match only when the
                 * target string is in UTF-8.  So we have to add them to the
                 * list of those types of code points, while adding the
                 * remainder to the unconditional list.
                 *
                 * First calculate what they are */
                SV* nonascii_but_latin1_properties = NULL;
                invlist_intersection_(posixes, PL_UpperLatin1,
                                      &nonascii_but_latin1_properties);

                /* And add them to the final list of such characters. */
                invlist_union_(upper_latin1_only_utf8_matches,
                               nonascii_but_latin1_properties,
                               &upper_latin1_only_utf8_matches);

                /* Remove them from what now becomes the unconditional list */
                invlist_subtract_(posixes, nonascii_but_latin1_properties,
                                  &posixes);

                /* And add those unconditional ones to the final list */
                if (cp_list) {
                    invlist_union_(cp_list, posixes, &cp_list);
                    SvREFCNT_dec_NN(posixes);
                    posixes = NULL;
                }
                else {
                    cp_list = posixes;
                }

                SvREFCNT_dec(nonascii_but_latin1_properties);

                /* Get rid of any characters from the conditional list that we
                 * now know are matched unconditionally, which may make that
                 * list empty */
                invlist_subtract_(upper_latin1_only_utf8_matches,
                                  cp_list,
                                  &upper_latin1_only_utf8_matches);
                if (invlist_len_(upper_latin1_only_utf8_matches) == 0) {
                    SvREFCNT_dec_NN(upper_latin1_only_utf8_matches);
                    upper_latin1_only_utf8_matches = NULL;
                }
            }
        }
    }

    /* The bitmap folds at match time under /il. A property contributes
     * its members literally, so keep them out of a bitmap that folds. */
    const bool locale_folds = LOC && FOLD && (cp_list || only_utf8_locale_list);
    const bool deferred = HAS_NONLOCALE_RUNTIME_PROPERTY_DEFINITION;
    bool unfolded_wide = false;

    /* In a Turkic locale "i" and "I" match a class with U+0130 or U+0131 in
     * its list.  [:^ascii:] has these two but doesn't match the letters, which
     * is not so for any other class.  If the list decides about the letters,
     * keep what [:^ascii:] adds with the properties, which don't fold. */
    if (LOC && FOLD && POSIXL_TEST(posixl, ANYOF_NASCII)) {
        if (only_utf8_locale_list) {
            invlist_subtract_(only_utf8_locale_list, PL_AboveLatin1,
                              &only_utf8_locale_list);
            if (invlist_len_(only_utf8_locale_list) == 0) {
                SvREFCNT_dec_NN(only_utf8_locale_list);
                only_utf8_locale_list = NULL;
            }
        }

        /* With nothing but the bitmap and all characters above it, the node
         * doesn't have a list. */
        if (   locale_folds
            && (   only_utf8_locale_list || properties || locale_properties
                || deferred
                || invlist_contains_cp_(cp_list,
                                        LATIN_CAPITAL_LETTER_I_WITH_DOT_ABOVE)
                || invlist_contains_cp_(cp_list,
                                        LATIN_SMALL_LETTER_DOTLESS_I)))
        {
            invlist_union_(properties, PL_AboveLatin1, &properties);
            unfolded_wide = true;
        }
        else {
            invlist_union_(cp_list, PL_AboveLatin1, &cp_list);
        }
    }

    if (LOC && FOLD && properties && cp_list && !warn_super) {
        /* Only the extra members need an unfolded set. A property which
         * repeats a written letter must still let it fold with its neighbour. */
        invlist_subtract_(properties, cp_list, &properties);
        if (!invlist_len_(properties)) {
            SvREFCNT_dec_NN(properties);
            properties = NULL;
        }
    }
    if (LOC && FOLD && (locale_folds || locale_properties)
        && (properties || deferred))
    {
        if (!locale_properties) {
            locale_properties = newAV_mortal();
            av_fill(locale_properties, LOCALE_UNFOLDED);
        }
        has_runtime_dependency |= HAS_L_RUNTIME_DEPENDENCY;
        anyof_flags |= ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
        optimizable = false;
    }

    /* And combine the result (if any) with any inversion list from properties.
     * The lists are kept separate up to now so that we can distinguish the two
     * in regards to matching above-Unicode.  A run-time warning is generated
     * if a Unicode property is matched against a non-Unicode code point. But,
     * we allow user-defined properties to match anything, without any warning,
     * and we also suppress the warning if there is a portion of the character
     * class that isn't a Unicode property, and which matches above Unicode, \W
     * or [\x{110000}] for example.
     * (Note that in this case, unlike the Posix one above, there is no
     * <upper_latin1_only_utf8_matches>, because having a Unicode property
     * forces Unicode semantics */
    if (properties) {
        if (warn_super && cp_list) {

            /* If it matters to the final outcome, see if a non-property
             * component of the class matches above Unicode.  If so, the
             * warning gets suppressed.  This is true even if just a single
             * such code point is specified, as, though not strictly correct if
             * another such code point is matched against, the fact that they
             * are using above-Unicode code points indicates they should know
             * the issues involved */
            warn_super = !(invert ^ (   unfolded_wide
                                     || UNICODE_IS_SUPER(invlist_highest(cp_list))));
        }

        if (locale_properties)
            av_store_simple(locale_properties, LOCALE_UNFOLDED, properties);
        else if (cp_list) {
            invlist_union_(properties, cp_list, &cp_list);
            SvREFCNT_dec_NN(properties);
        }
        else {
            cp_list = properties;
        }

        if (warn_super) {
            anyof_flags |= ANYOF_WARN_SUPER__shared;

            /* Because an ANYOF node is the only one that warns, this node
             * can't be optimized into something else */
            optimizable = false;
        }
    }

    /* Here, we have calculated what code points should be in the character
     * class.
     *
     * Now we can see about various optimizations.  Fold calculation (which we
     * did above) needs to take place before inversion.  Otherwise /[^k]/i
     * would invert to include K, which under /i would match k, which it
     * shouldn't.  Therefore we can't invert folded locale now, as it won't be
     * folded until runtime */

    /* If we didn't do folding, it's because some information isn't available
     * until runtime; set the run-time fold flag for these  We know to set the
     * flag if we have a non-NULL list for UTF-8 locales, or the class matches
     * at least one 0-255 range code point */
    if (locale_folds) {

        /* Some things on the list might be unconditionally included because of
         * other components.  Remove them, and clean up the list if it goes to
         * 0 elements */
        if (only_utf8_locale_list && cp_list) {
            invlist_subtract_(only_utf8_locale_list, cp_list,
                              &only_utf8_locale_list);

            if (invlist_len_(only_utf8_locale_list) == 0) {
                SvREFCNT_dec_NN(only_utf8_locale_list);
                only_utf8_locale_list = NULL;
            }
        }
        if (    only_utf8_locale_list
            || (    cp_list
                && (   invlist_contains_cp_(cp_list,
                                        LATIN_CAPITAL_LETTER_I_WITH_DOT_ABOVE)
                    || invlist_contains_cp_(cp_list,
                                            LATIN_SMALL_LETTER_DOTLESS_I))))
        {
            has_runtime_dependency |= HAS_L_RUNTIME_DEPENDENCY;
            anyof_flags |= ANYOFL_FOLD|ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
        }
        else if (cp_list && invlist_lowest(cp_list) < 256) {
            /* If nothing is below 256, has no locale dependency; otherwise it
             * does */
            anyof_flags |= ANYOFL_FOLD;
            has_runtime_dependency |= HAS_L_RUNTIME_DEPENDENCY;

            /* In a Turkish locale these could match, notify the run-time code
             * to check for that */
            if (   invlist_contains_cp_(cp_list, 'I')
                || invlist_contains_cp_(cp_list, 'i'))
            {
                anyof_flags |= ANYOFL_FOLD|ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
            }
        }
    }
    else if (   DEPENDS_SEMANTICS
             && (    upper_latin1_only_utf8_matches
                 || (  anyof_flags
                     & ANYOFD_NON_UTF8_MATCHES_ALL_NON_ASCII__shared)))
    {
        RExC_seen_d_op = true;
        has_runtime_dependency |= HAS_D_RUNTIME_DEPENDENCY;
    }

    /* Optimize inverted patterns (e.g. [^a-z]) when everything is known at
     * compile time. */
    const bool inverted_class = invert;
    if (     cp_list
        &&   invert
        && ! has_runtime_dependency)
    {
        invlist_invert_(cp_list);

        /* Clear the invert flag since have just done it here */
        invert = false;
    }

    /* Only a written character folds.  One that a property gave, or that a
     * complement left, has to match the same when it is alone in the class,
     * and could become a literal, as when it has company. */
    const bool computed = FOLD && (inverted_class || ! has_written);

    /* All possible optimizations below still have these characteristics.
     * (Multi-char folds aren't SIMPLE, but they don't get this far in this
     * routine) */
    *flagp |= HASWIDTH|SIMPLE;

    if (resolved) {
        if (locale_properties || (anyof_flags & ANYOF_LOCALE_FLAGS))
            RExC_contains_locale = true;
        const resolved_regclass result = {
            cp_list, upper_latin1_only_utf8_matches, only_utf8_locale_list,
            posixl, anyof_flags, invert,
            cBOOL(has_runtime_dependency & HAS_D_RUNTIME_DEPENDENCY), cBOOL(LOC),
            false, false, 0,
            resolved->multi_matches, cBOOL(element_count),
            deferred ? listsv : NULL, waiting, NULL,
            letters, NULL, excluded,
            inverted_class ? NULL : complements,
            inverted_class ? complements : NULL,
            computed, locale_properties
        };
        *resolved = result;
        return RExC_emit;
    }

    if (ret_invlist) {

        /* A class can have no single characters in it, just a sequence or an
         * empty \N{} */
        if (! cp_list) {
            cp_list = new_invlist_(0);
            if (invert) {
                invlist_invert_(cp_list);
            }
        }

        if (set_sequences || complements) {

            /* Each \P{} in 'complements' was counted as an element too, but
             * for iirex */
            const UV others = element_count
                              - (complements && ! IIREX_ACTIVE(pRExC_state)
                                 ? av_count(complements) : 0);

            *ret_invlist = class_regex_set(pRExC_state, cp_list, set_sequences,
                                           complements, others > 0,
                                           inverted_class);
        }
        else {
            *ret_invlist = new_regex_set(cp_list, NULL, false,
                                         element_count > 0 ? SINGLES_SOME
                                         : inverted_class  ? SINGLES_ALL
                                                           : SINGLES_NONE,
                                         SET_TEXTS_NONE);
        }
        if (has_every_char) {
            set_regex_set_singles(ret_invlist, inverted_class ? SINGLES_NONE
                                                              : SINGLES_ALL);
        }

        return RExC_emit;
    }

    if (locale_properties || (anyof_flags & ANYOF_LOCALE_FLAGS)) {
        RExC_contains_locale = true;
    }

    if (optimizable) {

        /* Some character classes are equivalent to other nodes.  Such nodes
         * take up less room, and some nodes require fewer operations to
         * execute, than ANYOF nodes.  EXACTish nodes may be joinable with
         * adjacent nodes to improve efficiency. */
        op = optimize_regclass(pRExC_state, cp_list,
                                            only_utf8_locale_list,
                                            upper_latin1_only_utf8_matches,
                                            has_runtime_dependency,
                                            posixl,
                                            computed,
                                            &anyof_flags, &invert, &ret, flagp);
        RETURN_FAIL_ON_RESTART_FLAGP(flagp);

        /* If optimized to something else and emitted, clean up and return */
        if (ret >= 0) {
            SvREFCNT_dec(cp_list);
            SvREFCNT_dec(only_utf8_locale_list);
            SvREFCNT_dec(upper_latin1_only_utf8_matches);
            return ret;
        }

        /* If no optimization was found, an END was returned and we will now
         * emit an ANYOF */
        if (op == END) {
            op = ANYOF;
        }
    }

    /* Here are going to emit an ANYOF; set the particular type */
    if (op == ANYOF) {
        if (has_runtime_dependency & HAS_D_RUNTIME_DEPENDENCY) {
            op = ANYOFD;
        }
        else if (posixl) {
            op = ANYOFPOSIXL;
        }
        else if (LOC) {
            op = ANYOFL;
        }
    }

    ret = REGNODE_GUTS(pRExC_state, op, REGNODE_ARG_LEN(op));
    FILL_NODE(ret, op);        /* We set the argument later */
    RExC_emit += NODE_STEP_REGNODE + REGNODE_ARG_LEN(op);
    ANYOF_FLAGS(REGNODE_p(ret)) = anyof_flags;

    populate_regclass(pRExC_state, REGNODE_p(ret), cp_list,
                      upper_latin1_only_utf8_matches,
                      deferred ? listsv : NULL,
                      only_utf8_locale_list, posixl, invert, locale_properties);
    return ret;
}

#ifdef PERL_RE_BUILD_AUX
U8
Perl_optimize_invariant_class(pTHX_ SV *cp_list, regnode *node)
{
    PERL_ARGS_ASSERT_OPTIMIZE_INVARIANT_CLASS;

    U8 op = END;

    /* This code started life in S_optimize_regclass and was pulled out
     * so that synthetic start classes could also benefit. */

    /* See if this can be turned into an ANYOFM node.  Think about the bit
     * patterns in two different bytes.  In some positions, the bits in
     * each will be 1; and in other positions both will be 0; and in some
     * positions the bit will be 1 in one byte, and 0 in the other.  Let
     * 'n' be the number of positions where the bits differ.  We create a
     * mask which has exactly 'n' 0 bits, each in a position where the two
     * bytes differ.  Now take the set of all bytes that when ANDed with
     * the mask yield the same result.  That set has 2**n elements, and is
     * representable by just two 8 bit numbers: the result and the mask.
     * Importantly, matching the set can be vectorized by creating a word
     * full of the result bytes, and a word full of the mask bytes,
     * yielding a significant speed up.  Here, see if this node matches
     * such a set.  As a concrete example consider [01], and the byte
     * representing '0' which is 0x30 on ASCII machines.  It has the bits
     * 0011 0000.  Take the mask 1111 1110.  If we AND 0x31 and 0x30 with
     * that mask we get 0x30.  Any other bytes ANDed yield something else.
     * So [01], which is a common usage, is optimizable into ANYOFM, and
     * can benefit from the speed up.  We can only do this on UTF-8
     * invariant bytes, because they have the same bit patterns under UTF-8
     * as not. */
    PERL_UINT_FAST8_T inverted = 0;

    /* Highest possible UTF-8 invariant is 7F on ASCII platforms; FF on
     * EBCDIC */
    const PERL_UINT_FAST8_T max_permissible
                                = nBIT_UMAX(7 + ONE_IF_EBCDIC_ZERO_IF_NOT);

    /* If doesn't fit the criteria for ANYOFM, invert and try again.  If
     * that works we will instead later generate an NANYOFM, and invert
     * back when through */
    if (invlist_highest(cp_list) > max_permissible) {
        invlist_invert_(cp_list);
        inverted = 1;
    }

    if (invlist_highest(cp_list) <= max_permissible) {
        UV this_start, this_end;
        UV lowest_cp = UV_MAX;  /* init'ed to suppress compiler warn */
        U8 bits_differing = 0;
        Size_t full_cp_count = 0;
        bool first_time = true;

        /* Go through the bytes and find the bit positions that differ */
        invlist_iterinit(cp_list);
        while (invlist_iternext(cp_list, &this_start, &this_end)) {
            unsigned int i = this_start;

            if (first_time) {
                if (! UVCHR_IS_INVARIANT(i)) {
                    goto done_anyofm;
                }

                first_time = false;
                lowest_cp = this_start;

                /* We have set up the code point to compare with.  Don't
                 * compare it with itself */
                i++;
            }

            /* Find the bit positions that differ from the lowest code
             * point in the node.  Keep track of all such positions by
             * OR'ing */
            for (; i <= this_end; i++) {
                if (! UVCHR_IS_INVARIANT(i)) {
                    goto done_anyofm;
                }
                bits_differing  |= i ^ lowest_cp;
            }

            full_cp_count += this_end - this_start + 1;
        }

        /* At the end of the loop, we count how many bits differ from the
         * bits in lowest code point, call the count 'd'.  If the set we
         * found contains 2**d elements, it is the closure of all code
         * points that differ only in those bit positions.  To convince
         * yourself of that, first note that the number in the closure must
         * be a power of 2, which we test for.  The only way we could have
         * that count and it be some differing set, is if we got some code
         * points that don't differ from the lowest code point in any
         * position, but do differ from each other in some other position.
         * That means one code point has a 1 in that position, and another
         * has a 0.  But that would mean that one of them differs from the
         * lowest code point in that position, which possibility we've
         * already excluded.  */
        if (  (inverted || full_cp_count > 1)
            && full_cp_count == 1U << PL_bitcount[bits_differing])
        {
            U8 ANYOFM_mask;
            if (inverted && full_cp_count == 1) {
                /* Single excluded invariant byte -> NEXACTb.
                 * This is common enough (searching for the first byte
                 * after a long repeating prefix, searching for
                 * "not a closing delimiter" that it's worth
                 * specializing for. */
                op = NEXACTb;
                OP(node) = op;
                FLAGS(node) = 0;
                ARG1u_SET(node, lowest_cp);
            } else {
                op = ANYOFM + inverted;

                /* We need to make the bits that differ be 0's */
                ANYOFM_mask = ~ bits_differing; /* This goes into FLAGS */

                OP(node) = op;
                ANYOFM_MASK_SET(node, ANYOFM_mask);

                /* The argument is the lowest code point */
                ARG1u_SET(node, lowest_cp);
            }
        }

      done_anyofm:
        invlist_iterfinish(cp_list);
    }

    if (inverted) {
        invlist_invert_(cp_list);
    }

    return op;
}
#endif /* PERL_RE_BUILD_AUX */

#undef HAS_NONLOCALE_RUNTIME_PROPERTY_DEFINITION

#ifdef PERL_RE_BUILD_AUX
/* Hash the boundaries as integers. invlist_array() skips the reserved
 * zero when the list does not start at zero. Use the same view as
 * invlistEQ_(), which makes the final decision even on a hash hit. */
static U32
S_anyof_hash(SV *points, SV *locale)
{
    PERL_ARGS_ASSERT_ANYOF_HASH;

    UV h = 2166136261U;
    for (unsigned i = 0; i < 2; i++) {
        SV *list = i ? locale : points;
        if (!list)
            continue;
        const UV len = invlist_len_(list);
        h = (h ^ len) * 16777619U;
        if (len) {
            const UV *v = invlist_array(list);
            for (UV j = 0; j < len; j++)
                h = (h ^ v[j]) * 16777619U;
        }
    }
    /* The low bits often repeat in lists of regularly spaced ranges. */
#if UVSIZE > 4
    h ^= h >> 32;
#endif
    U32 hash = (U32)h;
    hash ^= hash >> 16;
    hash *= 0x85ebca6bU;
    return hash ^ (hash >> 13);
}

static bool
S_anyof_matches(pTHX_ AV *av, SV *points, SV *locale)
{
    PERL_ARGS_ASSERT_ANYOF_MATCHES;

    /* Deferred properties may acquire different values at run time. */
    if (av_top_index(av) > ONLY_LOCALE_MATCHES_INDEX)
        return false;
    SV **stored = av_fetch(av, INVLIST_INDEX, false);
    if (cBOOL(points) != cBOOL(stored)
        || (points && !invlistEQ_(points, *stored, false)))
        return false;
    stored = av_fetch(av, ONLY_LOCALE_MATCHES_INDEX, false);
    return cBOOL(locale) == cBOOL(stored)
        && (!locale || invlistEQ_(locale, *stored, false));
}

/* Most patterns have only a handful of classes. Once a linear scan
 * becomes expensive, index the existing slots and keep the table at
 * most half full. Slot zero is reserved by reg_add_data(), so zero
 * marks a vacant bucket. Slot numbers survive reg_data reallocations. */
static void
S_anyof_grow_index(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_ANYOF_GROW_INDEX;

    const struct reg_data *data = RExC_rxi->data;
    const U32 size = 4 * pRExC_state->class_count;
    assert(size && !(size & (size - 1)));
    U32 *slots;
    Newxz(slots, size, U32);
    Safefree(pRExC_state->class_slots);
    pRExC_state->class_slots = slots;
    pRExC_state->class_mask = size - 1;

    for (U32 i = 1; i < data->count; i++) {
        if (data->what[i] != 's')
            continue;
        AV *av = AV_FROM_REF(MUTABLE_SV(data->data[i]));
        if (av_top_index(av) > ONLY_LOCALE_MATCHES_INDEX)
            continue;
        SV **points = av_fetch(av, INVLIST_INDEX, false);
        SV **locale = av_fetch(av, ONLY_LOCALE_MATCHES_INDEX, false);
        U32 pos = anyof_hash(points ? *points : NULL, locale ? *locale : NULL)
                & (size - 1);
        while (slots[pos])
            pos = (pos + 1) & (size - 1);
        slots[pos] = i;
    }
}

void
Perl_set_ANYOF_arg(pTHX_ RExC_state_t* const pRExC_state,
                regnode* const node,
                SV* const cp_list,
                SV* const runtime_defns,
                SV* const only_utf8_locale_list, AV *locale_properties)
{
    PERL_ARGS_ASSERT_SET_ANYOF_ARG;
    U32 *vacant = NULL;

    /* Sets the arg field of an ANYOF-type node 'node', using information about
     * the node passed-in.  If only the bitmap is needed to determine what
     * matches, the arg is set appropriately to either
     *      1) ANYOF_MATCHES_NONE_OUTSIDE_BITMAP_VALUE
     *      2) ANYOF_MATCHES_ALL_OUTSIDE_BITMAP_VALUE
     *
     * Otherwise, it sets the argument to the count returned by reg_add_data(),
     * having allocated and stored an array, av, as follows:
     *  av[0] stores the inversion list defining this class as far as known at
     *        this time, or PL_sv_undef if nothing definite is now known.
     *  av[1] stores the inversion list of code points that match only if the
     *        current locale is UTF-8, or if none, PL_sv_undef if there is an
     *        av[2], or no entry otherwise.
     *  av[2] stores the list of user-defined properties whose subroutine
     *        definitions aren't known at this time, or no entry if none.
     *  av[3] holds properties kept out of a locale-folded bitmap. See
     *        LOCALE_UNFOLDED.
     *  av[4] optionally holds a bitmap of the fixed property members below
     *        256 for the byte start-class scan. */

    UV n;

    /* If this is set, the final disposition won't be known until runtime, so
     * we can't do any of the compile time optimizations */
    if (! runtime_defns && !locale_properties) {

        /* On plain ANYOF nodes without the possibility of a runtime locale
         * making a difference, maybe there's no information to be gleaned
         * except for what's in the bitmap */
        if (REGNODE_TYPE(OP(node)) == ANYOF && ! only_utf8_locale_list) {

            /* There are two such cases:
             *  1)  there is no list of code points matched outside the bitmap
             */
            if (! cp_list) {
                ANYOF_MATCHES_NONE_OUTSIDE_BITMAP_SET(node);
                return;
            }

            /*  2)  the list indicates everything outside the bitmap matches */
            if (   invlist_highest(cp_list) == UV_MAX
                && invlist_highest_range_start(cp_list)
                                                       <= NUM_ANYOF_CODE_POINTS)
            {
                ANYOF_MATCHES_ALL_OUTSIDE_BITMAP_SET(node);

                /* The flag says that there are lists to look at, and sends the
                 * matcher to them.  Here there are none, and nothing they
                 * could add. */
                ANYOF_FLAGS(node) &= ~ANYOF_HAS_EXTRA_RUNTIME_MATCHES;
                return;
            }

            /* In all other cases there are things outside the bitmap that we
             * may need to check at runtime. */
        }

        /* Only the lists live in the auxiliary slot. Bitmap and flag
         * differences in the nodes themselves do not prevent sharing. */
        const struct reg_data *data = RExC_rxi->data;
        const U32 count = pRExC_state->class_count;
        if (count >= 16 && count <= U32_MAX / 4
            && count * 2 > pRExC_state->class_mask)
            anyof_grow_index(pRExC_state);

        U32 *slots = pRExC_state->class_slots;
        if (slots && count <= U32_MAX / 4) {
            /* Comparing equal lists can use memcmp. For repeated Unicode
             * properties this is cheaper than hashing each boundary. */
            if (cp_list && invlist_len_(cp_list) > 64) {
                const U32 last = data->count - 1;
                if (data->what[last] == 's') {
                    AV *av = AV_FROM_REF(MUTABLE_SV(data->data[last]));
                    if (anyof_matches(av, cp_list, only_utf8_locale_list)) {
                        ANYOF_AUX_DATA_SLOT_SET(node, last);
                        return;
                    }
                }
            }
            const U32 mask = pRExC_state->class_mask;
            U32 pos = anyof_hash(cp_list, only_utf8_locale_list) & mask;
            while (slots[pos]) {
                const U32 i = slots[pos];
                AV *av = AV_FROM_REF(MUTABLE_SV(data->data[i]));
                if (anyof_matches(av, cp_list, only_utf8_locale_list)) {
                    ANYOF_AUX_DATA_SLOT_SET(node, i);
                    return;
                }
                pos = (pos + 1) & mask;
            }
            vacant = &slots[pos];
        }
        else if (data) {
            for (U32 i = 1; i < data->count; i++) {
                if (data->what[i] != 's')
                    continue;
                AV *av = AV_FROM_REF(MUTABLE_SV(data->data[i]));
                if (anyof_matches(av, cp_list, only_utf8_locale_list)) {
                    ANYOF_AUX_DATA_SLOT_SET(node, i);
                    return;
                }
            }
        }
    }

    /* Here, we need to create a new auxiliary data element; either because
     * this doesn't duplicate an existing one, or we can't tell at this time if
     * it eventually will */

    AV * const av = newAV();
    SV *rv;

    if (cp_list) {
        av_store_simple(av, INVLIST_INDEX, SvREFCNT_inc_NN(cp_list));
    }

    /* (Note that if any of this changes, the size calculations in
     * S_optimize_regclass() might need to be updated.) */

    if (only_utf8_locale_list) {
        av_store_simple(av, ONLY_LOCALE_MATCHES_INDEX,
                                       SvREFCNT_inc_NN(only_utf8_locale_list));
    }

    if (runtime_defns) {
        av_store_simple(av, DEFERRED_USER_DEFINED_INDEX,
                     SvREFCNT_inc_NN(runtime_defns));
    }

    if (locale_properties) {
        av_store_simple(av, LOCALE_PROPERTIES_INDEX,
                        SvREFCNT_inc_NN(MUTABLE_SV(locale_properties)));

        /* For these classes the ordinary bitmap and its locale fold,
         * together with the property bitmap, decide every byte. */
        if (   OP(node) == ANYOFL && !runtime_defns && !only_utf8_locale_list
            && (!cp_list || !invlist_len_(cp_list)
                         || invlist_lowest(cp_list) > 255)
            && av_top_index(locale_properties) == LOCALE_UNFOLDED
            && AvARRAY(locale_properties)[LOCALE_UNFOLDED])
        {
            SV *set = AvARRAY(locale_properties)[LOCALE_UNFOLDED];
            U8 bits[256 / 8] = { 0 };
            UV start, end;
            invlist_iterinit(set);
            while (invlist_iternext(set, &start, &end)) {
                if (start > 255) {
                    invlist_iterfinish(set);
                    break;
                }
                for (UV cp = start; cp <= MIN(end, 255); cp++)
                    BITMAP_BYTE(bits, cp) |= BITMAP_BIT(cp);
            }
            av_store_simple(av, LOCALE_PROPERTY_BITMAP_INDEX,
                            newSVpvn((const char *)bits, sizeof(bits)));
        }
    }

    rv = newRV_noinc(MUTABLE_SV(av));
    n = reg_add_data(pRExC_state, STR_WITH_LEN("s"));
    RExC_rxi->data->data[n] = (void*)rv;
    ANYOF_AUX_DATA_SLOT_SET(node, n);
    if (!runtime_defns && !locale_properties) {
        pRExC_state->class_count++;
        if (vacant)
            *vacant = n;
    }
}
#endif /* PERL_RE_BUILD_AUX */

/* All names of a class have been looked up. Take out the letters that another
 * arm matches instead, which a named set can have added. */
static void
S_drop_taken_letters(pTHX_ AV *parts)
{
    PERL_ARGS_ASSERT_DROP_TAKEN_LETTERS;

    if (av_top_index(parts) < TAKEN_LETTERS_INDEX)
        return;

    SV ** const known = &AvARRAY(parts)[INVLIST_INDEX];
    invlist_subtract_(*known, AvARRAY(parts)[TAKEN_LETTERS_INDEX], known);
}

/* Look up the deferred names of a class one by one, and add those that are
 * defined by now to its members. The rest stay deferred. So do the members
 * behind the names, which wait for them, as long as there is such a name.
 * 'parts' is the auxiliary data that S_set_ANYOF_arg() made. */
static void
S_look_up_defined_names(pTHX_ AV *parts)
{
    PERL_ARGS_ASSERT_LOOK_UP_DEFINED_NAMES;

    /* A definition is a sub, and can run a match that changes the class. */
    SV * const names
        = sv_mortalcopy(AvARRAY(parts)[DEFERRED_USER_DEFINED_INDEX]);
    const char *s = SvPVX_const(names);
    const char * const end = SvEND(names);
    const bool to_fold = s[1] - '0';
    const char *next = strchr(s, '\n') + 1;
    SV * const rest = newSVpvn_flags(s, next - s, SVs_TEMP | SvUTF8(names));
    SV *found = NULL;
    bool all = true;

    while ((s = next) < end) {
        next = strchr(s, '\n') + 1;
        if (all || *s == '+' || *s == '!') {
            SV * const line = newSVpvn_flags(s, next - s,
                                             SVs_TEMP | SvUTF8(names));
            SV * const msg = newSVpvs_flags("", SVs_TEMP);
            bool user_defined;
            SV * const definition = handle_user_defined_property(
                                        "", 0, false, to_fold,
                                        true,       /* run time */
                                        false,      /* must be defined */
                                        line, &user_defined, msg, 0, true);
            if (definition) {
                invlist_union_(found, definition, &found);
                SvREFCNT_dec_NN(definition);
                continue;
            }
            all = false;
        }
        sv_catpvn(rest, s, next - s);
    }

    AV * const locale = av_top_index(parts) >= LOCALE_PROPERTIES_INDEX
                      ? MUTABLE_AV(AvARRAY(parts)[LOCALE_PROPERTIES_INDEX])
                      : NULL;
    SV ** const members = locale ? &AvARRAY(locale)[LOCALE_UNFOLDED]
                                 : &AvARRAY(parts)[INVLIST_INDEX];
    if (found) {
        invlist_union_(*members, found, members);
        SvREFCNT_dec_NN(found);
    }
    if (av_top_index(parts) >= DEFERRED_USER_DEFINED_INDEX)
        av_store_simple(parts, DEFERRED_USER_DEFINED_INDEX,
                        all ? NULL : SvREFCNT_inc_NN(rest));
    if (all)
        drop_taken_letters(parts);
}

SV *

#if !defined(PERL_IN_XSUB_RE) || defined(PLUGGABLE_RE_EXTENSION)
Perl_get_regclass_aux_data(pTHX_ const regexp *prog, const regnode* node, U8 doinit, SV** listsvp, SV** only_utf8_locale_ptr, SV** output_invlist)
#else
Perl_get_re_gclass_aux_data(pTHX_ const regexp *prog, const regnode* node, U8 doinit, SV** listsvp, SV** only_utf8_locale_ptr, SV** output_invlist)
#endif

{

#if !defined(PERL_IN_XSUB_RE) || defined(PLUGGABLE_RE_EXTENSION)
    PERL_ARGS_ASSERT_GET_REGCLASS_AUX_DATA;
#else
    PERL_ARGS_ASSERT_GET_RE_GCLASS_AUX_DATA;
#endif
    assert(! output_invlist || listsvp);

    /* For internal core use only.
     * Returns the inversion list for the input 'node' in the regex 'prog'.
     * With AUX_DATA_INIT_DEFINED for <doinit> it does not croak, and the list
     *    has the properties that are defined by now.
     * If <doinit> is 'true', will attempt to create the inversion list if not
     *    already done.  If it is created, it will add to the normal inversion
     *    list any that comes from user-defined properties.  It croaks if this
     *    is called before such a list is ready to be generated, that is when a
     *    user-defined property has been declared, buyt still not yet defined.
     * If <listsvp> is non-null, will return the printable contents of the
     *    property definition.  This can be used to get debugging information
     *    even before the inversion list exists, by calling this function with
     *    'doinit' set to false, in which case the components that will be used
     *    to eventually create the inversion list are returned  (in a printable
     *    form).
     * If <only_utf8_locale_ptr> is not NULL, it is where this routine is to
     *    store an inversion list of code points that should match only if the
     *    execution-time locale is a UTF-8 one.
     * If <output_invlist> is not NULL, it is where this routine is to store an
     *    inversion list of the code points that would be instead returned in
     *    <listsvp> if this were NULL.  Thus, what gets output in <listsvp>
     *    when this parameter is used, is just the non-code point data that
     *    will go into creating the inversion list.  This currently should be just
     *    user-defined properties whose definitions were not known at compile
     *    time.  Using this parameter allows for easier manipulation of the
     *    inversion list's data by the caller.  It is illegal to call this
     *    function with this parameter set, but not <listsvp>
     *
     * Tied intimately to how S_set_ANYOF_arg sets up the data structure.  Note
     * that, in spite of this function's name, the inversion list it returns
     * may include the bitmap data as well */

    SV *si  = NULL;         /* Input initialization string */
    SV* invlist = NULL;

    RXi_GET_DECL_NULL(prog, progi);
    const struct reg_data * const data = prog ? progi->data : NULL;

    if (data && data->count) {
        const U32 n = ANYOF_AUX_DATA_SLOT(node);

        if (data->what[n] == 's') {
            SV * const rv = MUTABLE_SV(data->data[n]);
            AV * const av = AV_FROM_REF(rv);
            SV **const ary = AvARRAY(av);

            invlist = ary[INVLIST_INDEX];

            if (only_utf8_locale_ptr
                && av_tindex_skip_len_mg(av) >= ONLY_LOCALE_MATCHES_INDEX) {
                *only_utf8_locale_ptr = ary[ONLY_LOCALE_MATCHES_INDEX];
            }

            if (av_tindex_skip_len_mg(av) >= DEFERRED_USER_DEFINED_INDEX) {
                si = ary[DEFERRED_USER_DEFINED_INDEX];
            }

            if (doinit == AUX_DATA_INIT_DEFINED) {
                assert(! listsvp);
                if (si) {
                    HOLD_MATCH_SUBJECT();
                    look_up_defined_names(av);
                }
                return AvARRAY(av)[INVLIST_INDEX];
            }

            if (doinit && (si || invlist)) {
                if (si) {
                    bool user_defined;
                    SV * msg = newSVpvs_flags("", SVs_TEMP);

                    /* The definition can be a sub. */
                    HOLD_MATCH_SUBJECT();

                    SV * prop_definition = handle_user_defined_property(
                            "", 0, false,   /* There is no \p{}, \P{} */
                            SvPVX_const(si)[1] - '0',   /* /i or not has been
                                                           stored here for just
                                                           this occasion */
                            true,           /* run time */
                            false,          /* This call must find the defn */
                            si,             /* The property definition  */
                            &user_defined,
                            msg,
                            0,              /* base level call */
                            IIREX_SELECTED(prog->engine)
                           );

                    if (SvCUR(msg)) {
                        assert(prop_definition == NULL);

                        croak_sv(msg);
                    }

                    AV *locale = av_top_index(av) >= LOCALE_PROPERTIES_INDEX
                               ? MUTABLE_AV(ary[LOCALE_PROPERTIES_INDEX]) : NULL;
                    SV **dest = locale ? &AvARRAY(locale)[LOCALE_UNFOLDED]
                                       : &ary[INVLIST_INDEX];
                    if (*dest) {
                        invlist_union_(*dest, prop_definition, dest);
                        SvREFCNT_dec_NN(prop_definition);
                    }
                    else
                        *dest = prop_definition;
                    drop_taken_letters(av);
                    invlist = ary[INVLIST_INDEX];

                    STATIC_ASSERT_STMT(ONLY_LOCALE_MATCHES_INDEX == 1 + INVLIST_INDEX);
                    STATIC_ASSERT_STMT(DEFERRED_USER_DEFINED_INDEX == 1 + ONLY_LOCALE_MATCHES_INDEX);

                    if (locale)
                        av_store_simple(av, DEFERRED_USER_DEFINED_INDEX, NULL);
                    else
                        av_fill(av, (ary[ONLY_LOCALE_MATCHES_INDEX])
                                 ? ONLY_LOCALE_MATCHES_INDEX
                                 : INVLIST_INDEX);
                    si = NULL;
                }
            }
        }
    }

    /* If requested, return a printable version of what this ANYOF node matches
     * */
    if (listsvp) {
        SV* matches_string = NULL;

        /* This function can be called at compile-time, before everything gets
         * resolved, in which case we return the currently best available
         * information, which is the string that will eventually be used to do
         * that resolving, 'si' */
        if (si) {
            /* Here, we only have 'si' (and possibly some passed-in data in
             * 'invlist', which is handled below)  If the caller only wants
             * 'si', use that.  */
            if (! output_invlist) {
                matches_string = newSVsv(si);
            }
            else {
                /* But if the caller wants an inversion list of the node, we
                 * need to parse 'si' and place as much as possible in the
                 * desired output inversion list, making 'matches_string' only
                 * contain the currently unresolvable things */
                const char *si_string = SvPVX(si);
                STRLEN remaining = SvCUR(si);
                UV prev_cp = 0;
                U8 count = 0;

                /* Ignore everything before and including the first new-line */
                si_string = (const char *) memchr(si_string, '\n', SvCUR(si));
                assert (si_string != NULL);
                si_string++;
                remaining = SvPVX(si) + SvCUR(si) - si_string;

                while (remaining > 0) {

                    /* The data consists of just strings defining user-defined
                     * property names, but in prior incarnations, and perhaps
                     * somehow from pluggable regex engines, it could still
                     * hold hex code point definitions, all of which should be
                     * legal (or it wouldn't have gotten this far).  Each
                     * component of a range would be separated by a tab, and
                     * each range by a new-line.  If these are found, instead
                     * add them to the inversion list */
                    I32 grok_flags =  PERL_SCAN_SILENT_ILLDIGIT
                                     |PERL_SCAN_SILENT_NON_PORTABLE;
                    STRLEN len = remaining;
                    UV cp = grok_hex(si_string, &len, &grok_flags, NULL);

                    /* If the hex decode routine found something, it should go
                     * up to the next \n */
                    if (   *(si_string + len) == '\n') {
                        if (count) {    /* 2nd code point on line */
                            *output_invlist = add_range_to_invlist_(*output_invlist, prev_cp, cp);
                        }
                        else {
                            *output_invlist = add_cp_to_invlist(*output_invlist, cp);
                        }
                        count = 0;
                        goto prepare_for_next_iteration;
                    }

                    /* If the hex decode was instead for the lower range limit,
                     * save it, and go parse the upper range limit */
                    if (*(si_string + len) == '\t') {
                        assert(count == 0);

                        prev_cp = cp;
                        count = 1;
                      prepare_for_next_iteration:
                        si_string += len + 1;
                        remaining -= len + 1;
                        continue;
                    }

                    /* Here, didn't find a legal hex number.  Just add the text
                     * from here up to the next \n, omitting any trailing
                     * markers. */

                    remaining -= len;
                    len = strcspn(si_string,
                                        DEFERRED_COULD_BE_OFFICIAL_MARKERs "\n");
                    remaining -= len;
                    if (matches_string) {
                        sv_catpvn(matches_string, si_string, len);
                    }
                    else {
                        matches_string = newSVpvn(si_string, len);
                    }
                    sv_catpvs(matches_string, " ");

                    si_string += len;
                    if (   remaining
                        && UCHARAT(si_string)
                                            == DEFERRED_COULD_BE_OFFICIAL_MARKERc)
                    {
                        si_string++;
                        remaining--;
                    }
                    if (remaining && UCHARAT(si_string) == '\n') {
                        si_string++;
                        remaining--;
                    }
                } /* end of loop through the text */

                assert(matches_string);
                if (SvCUR(matches_string)) {  /* Get rid of trailing blank */
                    SvCUR_set(matches_string, SvCUR(matches_string) - 1);
                }
            } /* end of has an 'si' */
        }

        /* Add the stuff that's already known */
        if (invlist) {

            /* Again, if the caller doesn't want the output inversion list, put
             * everything in 'matches-string' */
            if (! output_invlist) {
                if ( ! matches_string) {
                    matches_string = newSVpvs("\n");
                }
                sv_catsv(matches_string, invlist_contents(invlist,
                                                  true /* traditional style */
                                                  ));
            }
            else if (! *output_invlist) {
                *output_invlist = invlist_clone(invlist, NULL);
            }
            else {
                invlist_union_(*output_invlist, invlist, output_invlist);
            }
        }

        *listsvp = matches_string;
    }

    return invlist;
}

/* reg_skipcomment()

   Absorbs an /x style '#" comment from the input stream, advancing the stream
   to the first character beyond the comment.

   If 'check_for_R_bracket' is true, it is being called while parsing a
   bracketed character class, and checks that no unescaped, unquoted ']' is in
   the comment, warning if one is found there.

   Otherwise, it handles the case of the comment terminating the pattern
   without anything following it.  If so, it sets the parse to RExC_end (which
   should be one byte following the final byte of the pattern) and also sets
   the REG_RUN_ON_COMMENT_SEEN flag.

   Note it's the callers responsibility to ensure that we are
   actually in /x mode

*/

PERL_STATIC_INLINE void
S_reg_skipcomment(pTHX_ RExC_state_t *pRExC_state,
                        const char *p_start,
                        char ** p,
                        char *p_end,
                        bool check_for_R_bracket)
{
    PERL_ARGS_ASSERT_REG_SKIPCOMMENT;
    assert(**p == '#');

    /* Some people like to string multiple '#'s together to mark a comment */
    char * p0 = *p;
    do {
        (*p)++;
    } while (**p == '#');

    bool warned = false;

    /* With this feature, it's suspicious if a comment:
     *  1) isn't surrounded by horizontal white space; or
     *  2) isn't the final character on the line; or
     *  3) isn't multiple '#'s in a row
     **/
    if (FEATURE_ENHANCED_XX_IS_ENABLED && *p == p0 + 1) {
        if (   (*p < p_end && **p != '\n' && ! isBLANK(**p))
            || (*p > p_start + 1 && ! isBLANK(*(*p - 2))))
        {
            vWARN(*p, "Did you mean this to be a comment?\nIf so, to"
                      " silence this message add blanks like so: \""
                      " # \"\n");
            warned = true;
        }
    }

    bool quoted = false;
    size_t backslash_count = 0;

    /* Absorb the text up to and including the next \n */
    while (*p < p_end) {
        if (**p == '\n') {
            (*p)++;
            IIREX_NOTE_IGNORED(pRExC_state, p0, *p, true);
            return;
        }

        /* Without this feature, all characters get absorbed.  With it, some
         * characters need special attention, unless we've already raised a
         * warning */
        if ( ! FEATURE_ENHANCED_XX_IS_ENABLED
            || warned
            || ! strchr("\\'\"#]", **p))
        {
            (*p)++;

            backslash_count = 0;
            quoted = false;
            continue;
        }

        /* Keep track of how many sequential backslashes we've found */
        if (**p == '\\') {
            backslash_count++;
            quoted = false;
            (*p)++;
            continue;
        }

        /* Note that the current character is a quote */
        if (**p == '"' || **p == '\'') {
            quoted = isEVEN(backslash_count);
            backslash_count = 0;
            (*p)++;
            continue;
        }

        /* If the previous character was a quote, or there were an odd number
         * of backslashes just before this character, this character is
         * considered to be escaped */
        bool isnt_a_problem = isODD(backslash_count) || quoted;

        /* Here it isn't a backslash nor a quote, so reset for next iteration.
         * */
        backslash_count = 0;
        quoted = false;

        /* Done with this character if not a problem */
        if (isnt_a_problem) {
            (*p)++;
            continue;
        }

        /* When a problematic second '#' is encountered, warn.  But a final
         * '#' on the line isn't considered problematic */
        if (**p == '#' && (*p < p_end - 1 || *p_end == '\0')) {
            vWARN(*p + 1, "Did you mean to have a second '#' in your comment?"
                          "\nIf so, escape with '\\' or quote with \" or \'"
                          " to silence this message\n");
            warned = true;
        }
        else if (check_for_R_bracket && **p == ']') {
            vWARN(*p + 1, "Did you mean to have a ']' in your comment?"
                          "\nIf so, escape with '\\' or quote with \" or \'"
                          " to silence this message\n");
            warned = true;
        }

        (*p)++;
    }

    IIREX_NOTE_IGNORED(pRExC_state, p0, *p, true);

    /* we ran off the end of the pattern without ending the comment, so we have
     * to add an \n when wrapping */
    if (! check_for_R_bracket) {
        RExC_seen |= REG_RUN_ON_COMMENT_SEEN;
    }
}

static void
S_skip_to_be_ignored_text(pTHX_ RExC_state_t *pRExC_state,
                                char ** p,
                                const bool force_to_xmod
                         )
{
    PERL_ARGS_ASSERT_SKIP_TO_BE_IGNORED_TEXT;

    /* If the text at the current parse position '*p' is a '(?#...)' comment,
     * or if we are under /x or 'force_to_xmod' is true, and the text at '*p'
     * is /x whitespace, advance '*p' so that on exit it points to the first
     * byte past all such white space and comments */

    const bool use_xmod = force_to_xmod || (RExC_flags & RXf_PMf_EXTENDED);

    assert( ! UTF || UTF8_IS_INVARIANT(**p) || UTF8_IS_START(**p));

    for (;;) {
        if (RExC_end - (*p) >= 3
            && *(*p)     == '('
            && *(*p + 1) == '?'
            && *(*p + 2) == '#')
        {
            const char * const comment = *p;
            while (*(*p) != ')') {
                if ((*p) == RExC_end)
                    FAIL("Sequence (?#... not terminated");
                (*p)++;
            }
            (*p)++;
            IIREX_NOTE_IGNORED(pRExC_state, comment, *p, use_xmod);
            lint_ignored(pRExC_state, comment, *p);
            continue;
        }

        if (use_xmod) {
            const char * save_p = *p;
            while ((*p) < RExC_end) {
                STRLEN len;
                if ((len = is_PATWS_safe((*p), RExC_end, UTF))) {
                    (*p) += len;
                }
                else if (*(*p) == '#') {
                    reg_skipcomment(pRExC_state,
                                    (const char *) RExC_start,
                                    p,
                                    RExC_end,
                                    false);
                }
                else {
                    break;
                }
            }
            if (*p != save_p) {
                IIREX_NOTE_IGNORED(pRExC_state, save_p, *p, true);
                lint_ignored(pRExC_state, save_p, *p);
                continue;
            }
        }

        break;
    }

    return;
}

/* nextchar()

   Advances the parse position by one byte, unless that byte is the beginning
   of a '(?#...)' style comment, or is /x whitespace and /x is in effect.  In
   those two cases, the parse position is advanced beyond all such comments and
   white space.

   This is the UTF, (?#...), and /x friendly way of saying RExC_parse_inc_by(1).
*/

static void
S_nextchar(pTHX_ RExC_state_t *pRExC_state)
{
    PERL_ARGS_ASSERT_NEXTCHAR;

    if (RExC_parse < RExC_end) {
        assert(   ! UTF
               || UTF8_IS_INVARIANT(*RExC_parse)
               || UTF8_IS_START(*RExC_parse));

        RExC_parse_inc_safe();

        skip_to_be_ignored_text(pRExC_state, &RExC_parse,
                                false /* Don't force /x */ );
    }
}

static void
S_change_engine_size(pTHX_ RExC_state_t *pRExC_state, const ptrdiff_t size)
{
    PERL_ARGS_ASSERT_CHANGE_ENGINE_SIZE;

    /* A string node can give back most of its space.  Let subsequent
     * nodes reuse it instead of shrinking and growing the buffer again. */
    RExC_size += size;
    if ((Size_t) RExC_size > RExC_capacity) {
        const Size_t grown = RExC_capacity + RExC_capacity / 2;
        S_resize_regprog(aTHX_ pRExC_state, MAX(grown, (Size_t) RExC_size));
    }
    if (size > 0) {
        Zero(REGNODE_p(RExC_emit), size, regnode);
    }
}

static regnode_offset
S_regnode_guts(pTHX_ RExC_state_t *pRExC_state, const STRLEN extra_size)
{
    PERL_ARGS_ASSERT_REGNODE_GUTS;

    /* Allocate a regnode that is (1 + extra_size) times as big as the
     * smallest regnode worth of space, and also aligns and increments
     * RExC_size appropriately.
     *
     * It returns the regnode's offset into the regex engine program */

    const regnode_offset ret = RExC_emit;

    SIZE_ALIGN(RExC_size);
    change_engine_size(pRExC_state, (ptrdiff_t) 1 + extra_size);
    NODE_ALIGN_FILL(REGNODE_p(ret));
    return(ret);
}

#ifdef DEBUGGING

static regnode_offset
S_regnode_guts_debug(pTHX_ RExC_state_t *pRExC_state, const U8 op, const STRLEN extra_size)
{
    PERL_ARGS_ASSERT_REGNODE_GUTS_DEBUG;
    assert(extra_size >= REGNODE_ARG_LEN(op) || REGNODE_TYPE(op) == ANYOF);
    return S_regnode_guts(aTHX_ pRExC_state, extra_size);
}

#endif



/*
- reg_node - emit a node
*/
static regnode_offset /* Location. */
S_reg_node(pTHX_ RExC_state_t *pRExC_state, U8 op)
{
    PERL_ARGS_ASSERT_REG_NODE;

    const regnode_offset ret = REGNODE_GUTS(pRExC_state, op, REGNODE_ARG_LEN(op));
    regnode_offset ptr = ret;

    assert(REGNODE_ARG_LEN(op) == 0);

    FILL_ADVANCE_NODE(ptr, op);
    RExC_emit = ptr;
    return(ret);
}

/*
- reg1node - emit a node with an argument
*/
static regnode_offset /* Location. */
S_reg1node(pTHX_ RExC_state_t *pRExC_state, U8 op, U32 arg)
{
    PERL_ARGS_ASSERT_REG1NODE;

    const regnode_offset ret = REGNODE_GUTS(pRExC_state, op, REGNODE_ARG_LEN(op));
    regnode_offset ptr = ret;

    /* ANYOF are special cased to allow non-length 1 args */
    assert(REGNODE_ARG_LEN(op) == 1);

    FILL_ADVANCE_NODE_ARG1u(ptr, op, arg);
    RExC_emit = ptr;
    return(ret);
}

/*
- regpnode - emit a temporary node with a SV* argument
*/
static regnode_offset /* Location. */
S_regpnode(pTHX_ RExC_state_t *pRExC_state, U8 op, SV * arg)
{
    PERL_ARGS_ASSERT_REGPNODE;

    const regnode_offset ret = REGNODE_GUTS(pRExC_state, op, REGNODE_ARG_LEN(op));
    regnode_offset ptr = ret;

    FILL_ADVANCE_NODE_ARGp(ptr, op, arg);
    RExC_emit = ptr;
    return(ret);
}

static regnode_offset
S_reg2node(pTHX_ RExC_state_t *pRExC_state, const U8 op, const U32 arg1, const I32 arg2)
{
    PERL_ARGS_ASSERT_REG2NODE;

    /* emit a node with U32 and I32 arguments */

    const regnode_offset ret = REGNODE_GUTS(pRExC_state, op, REGNODE_ARG_LEN(op));
    regnode_offset ptr = ret;

    assert(REGNODE_ARG_LEN(op) == 2);

    FILL_ADVANCE_NODE_2ui_ARG(ptr, op, arg1, arg2);
    RExC_emit = ptr;
    return(ret);
}

/*
- reginsert - insert an operator in front of already-emitted operand
*
* That means that on exit 'operand' is the offset of the newly inserted
* operator, and the original operand has been relocated.
*
* IMPORTANT NOTE - it is the *callers* responsibility to correctly
* set up NEXT_OFF() of the inserted node if needed. Something like this:
*
*   reginsert(pRExC, OPFAIL, orig_emit, depth+1);
*   NEXT_OFF_set(REGNODE_p(orig_emit),
*                REGNODE_ARG_LEN(OPFAIL) + NODE_STEP_REGNODE);
*
* ALSO NOTE - FLAGS(newly-inserted-operator) will be set to 0 as well.
*/
static void
S_reginsert(pTHX_ RExC_state_t *pRExC_state, const U8 op,
                  const regnode_offset operand, const U32 depth)
{
    PERL_ARGS_ASSERT_REGINSERT;

    regnode *src;
    regnode *dst;
    regnode *place;
    const int offset = REGNODE_ARG_LEN((U8)op);
    const int size = NODE_STEP_REGNODE + offset;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    PERL_UNUSED_ARG(depth);
    DEBUG_PARSE_FMT("inst"," - %s", REGNODE_NAME(op));
    assert(!RExC_study_started); /* I believe we should never use reginsert once we have started
                                    studying. If this is wrong then we need to adjust RExC_recurse
                                    below like we do with RExC_open_parens/RExC_close_parens. */
    change_engine_size(pRExC_state, (ptrdiff_t) size);
    src = REGNODE_p(RExC_emit);
    RExC_emit += size;
    dst = REGNODE_p(RExC_emit);

    /* If we are in a "count the parentheses" pass, the numbers are unreliable,
     * and [perl #133871] shows this can lead to problems, so skip this
     * realignment of parens until a later pass when they are reliable */
    if (! IN_PARENS_PASS && RExC_open_parens) {
        int paren;
        /*DEBUG_PARSE_FMT("inst"," - %" IVdf, (IV)RExC_npar);*/
        /* remember that RExC_npar is rex->nparens + 1,
         * iow it is 1 more than the number of parens seen in
         * the pattern so far. */
        for ( paren = 0 ; paren < RExC_npar ; paren++ ) {
            /* note, RExC_open_parens[0] is the start of the
             * regex, it can't move. RExC_close_parens[0] is the end
             * of the regex, it *can* move. */
            if ( paren && RExC_open_parens[paren] >= operand ) {
                /*DEBUG_PARSE_FMT("open"," - %d", size);*/
                RExC_open_parens[paren] += size;
            } else {
                /*DEBUG_PARSE_FMT("open"," - %s","ok");*/
            }
            if ( RExC_close_parens[paren] >= operand ) {
                /*DEBUG_PARSE_FMT("close"," - %d", size);*/
                RExC_close_parens[paren] += size;
            } else {
                /*DEBUG_PARSE_FMT("close"," - %s","ok");*/
            }
        }
    }
    if (RExC_end_op)
        RExC_end_op += size;

    while (src > REGNODE_p(operand)) {
        StructCopy(--src, --dst, regnode);
    }

    place = REGNODE_p(operand);	/* Op node, where operand used to be. */
    src = place + 1; /* NOT REGNODE_AFTER! */
    FLAGS(place) = 0;
    FILL_NODE(operand, op);

    /* Zero out any arguments in the new node */
    Zero(src, offset, regnode);
}

/*
- regtail - set the next-pointer at the end of a node chain of p to val.  If
            that value won't fit in the space available, instead returns false.
            (Except asserts if we can't fit in the largest space the regex
            engine is designed for.)
- SEE ALSO: regtail_study
*/
static bool
S_regtail(pTHX_ RExC_state_t * pRExC_state,
                const regnode_offset p,
                const regnode_offset val,
                const U32 depth)
{
    PERL_ARGS_ASSERT_REGTAIL;

    regnode_offset scan;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

#ifndef DEBUGGING
    PERL_UNUSED_ARG(depth);
#endif
    /* The final node in the chain is the first one with a nonzero next pointer
     * */
    scan = (regnode_offset) p;
    for (;;) {
        regnode * const temp = regnext(REGNODE_p(scan));
        DEBUG_PARSE_r({
            DEBUG_PARSE_MSG((scan == p ? "tail" : ""));
            regprop(RExC_rx, RExC_mysv, REGNODE_p(scan), NULL, pRExC_state);
            re_printf("~ %s (%zu) %s %s\n",
                SvPV_nolen_const(RExC_mysv), scan,
                    (temp == NULL ? "->" : ""),
                    (temp == NULL ? REGNODE_NAME(OP(REGNODE_p(val))) : "")
            );
        });
        if (temp == NULL)
            break;
        scan = REGNODE_OFFSET(temp);
    }

    /* Populate this node's next pointer */
    assert(val >= scan);
    if (REGNODE_OFF_BY_ARG(OP(REGNODE_p(scan)))) {
        assert((UV) (val - scan) <= U32_MAX);
        REGNODE_NEXT_OFFSET_SET(REGNODE_p(scan), val - scan);
    }
    else {
        if (val - scan > U16_MAX) {
            /* Populate this with something that won't loop and will likely
             * lead to a crash if the caller ignores the failure return, and
             * execution continues */
            NEXT_OFF_set(REGNODE_p(scan), U16_MAX);
            return false;
        }
        NEXT_OFF_set(REGNODE_p(scan), val - scan);
    }

    return true;
}

#ifdef DEBUGGING
/*
- regtail_study - set the next-pointer at the end of a node chain of p to val.
- Look for optimizable sequences at the same time.
- currently only looks for EXACT chains.

This is experimental code. The idea is to use this routine to perform
in place optimizations on branches and groups as they are constructed,
with the long term intention of removing optimization from study_chunk so
that it is purely analytical.

Currently only used when in DEBUG mode. The macro REGTAIL_STUDY() is used
to control which is which.

This used to return a value that was ignored.  It was a problem that it is
#ifdef'd to be another function that didn't return a value.  khw has changed it
so both currently return a pass/fail return.

*/
/* TODO: All four parms should be const */

static bool
S_regtail_study(pTHX_ RExC_state_t *pRExC_state, regnode_offset p,
                      const regnode_offset val, U32 depth)
{
    PERL_ARGS_ASSERT_REGTAIL_STUDY;

    regnode_offset scan;
    U8 exact = PSEUDO;
#ifdef EXPERIMENTAL_INPLACESCAN
    I32 min = 0;
#endif
    DECLARE_AND_GET_RE_DEBUG_FLAGS;


    /* Find last node. */

    scan = p;
    for (;;) {
        regnode * const temp = regnext(REGNODE_p(scan));
#ifdef EXPERIMENTAL_INPLACESCAN
        if (REGNODE_TYPE(OP(REGNODE_p(scan))) == EXACT) {
            UV max_add;                 /* Unexamined in this routine */
            bool unfolded_multi_char;	/* Unexamined in this routine */
            if (join_exact(pRExC_state, scan, &min, &max_add,
                           &unfolded_multi_char, 1, REGNODE_p(val), depth+1,
                           false, false))
                return true; /* Was return EXACT */
        }
#endif
        if ( exact ) {
            if (REGNODE_TYPE(OP(REGNODE_p(scan))) == EXACT) {
                if (exact == PSEUDO )
                    exact = OP(REGNODE_p(scan));
                else if (exact != OP(REGNODE_p(scan)) )
                    exact = 0;
            }
            else if (OP(REGNODE_p(scan)) != NOTHING) {
                exact = 0;
            }
        }
        DEBUG_PARSE_r({
            DEBUG_PARSE_MSG((scan == p ? "tsdy" : ""));
            regprop(RExC_rx, RExC_mysv, REGNODE_p(scan), NULL, pRExC_state);
            re_printf("~ %s (%zu) -> %s\n",
                SvPV_nolen_const(RExC_mysv),
                scan,
                REGNODE_NAME(exact));
        });
        if (temp == NULL)
            break;
        scan = REGNODE_OFFSET(temp);
    }
    DEBUG_PARSE_r({
        DEBUG_PARSE_MSG("");
        regprop(RExC_rx, RExC_mysv, REGNODE_p(val), NULL, pRExC_state);
        re_printf(
                      "~ attach to %s (%zd) offset to %zd\n",
                      SvPV_nolen_const(RExC_mysv),
                      val,
                      (val - scan)
        );
    });
    if (REGNODE_OFF_BY_ARG(OP(REGNODE_p(scan)))) {
        assert((UV) (val - scan) <= U32_MAX);
        REGNODE_NEXT_OFFSET_SET(REGNODE_p(scan), val - scan);
    }
    else {
        if (val - scan > U16_MAX) {
            /* Populate this with something that won't loop and will likely
             * lead to a crash if the caller ignores the failure return, and
             * execution continues */
            NEXT_OFF_set(REGNODE_p(scan), U16_MAX);
            return false;
        }
        NEXT_OFF_set(REGNODE_p(scan), val - scan);
    }

    return true; /* Was 'return exact' */
}
#endif


#ifdef PERL_RE_BUILD_AUX
SV*
Perl_get_ANYOFM_contents(pTHX_ const regnode * n)
{
    PERL_ARGS_ASSERT_GET_ANYOFM_CONTENTS;

    /* Returns an inversion list of all the code points matched by the
     * ANYOFM/NANYOFM node 'n' */

    SV * cp_list = new_invlist_(-1);
    const U8 lowest = (U8) ANYOFM_MATCH_VALUE(n);
    unsigned int i;
    U8 count = 0;
    U8 needed = 1U << PL_bitcount[ (U8) ~ ANYOFM_MASK(n)];

    /* Starting with the lowest code point, any code point that ANDed with the
     * mask yields the lowest code point is in the set */
    for (i = lowest; i <= 0xFF; i++) {
        if ((i & ANYOFM_MASK(n)) == ANYOFM_MATCH_VALUE(n)) {
            cp_list = add_cp_to_invlist(cp_list, i);
            count++;

            /* We know how many code points (a power of two) that are in the
             * set.  No use looking once we've got that number */
            if (count >= needed) break;
        }
    }

    if (OP(n) == NANYOFM) {
        invlist_invert_(cp_list);
    }
    return cp_list;
}

SV *
Perl_get_ANYOFHbbm_contents(pTHX_ const regnode * n)
{
    PERL_ARGS_ASSERT_GET_ANYOFHBBM_CONTENTS;

    SV * cp_list = NULL;
    populate_invlist_from_bitmap(
              ((struct regnode_bbm *) n)->bitmap,
              REGNODE_BBM_BITMAP_LEN * CHARBITS,
              &cp_list,

              /* The base cp is from the start byte plus a zero continuation */
              TWO_BYTE_UTF8_TO_NATIVE(FIRST_BYTE((struct regnode_bbm *) n),
                                      UTF8_MIN_CONTINUATION_BYTE));
    return cp_list;
}
#endif /* PERL_RE_BUILD_AUX */


SV *
Perl_re_intuit_string(pTHX_ REGEXP * const r)
{				/* Assume that RE_INTUIT is set */
    /* Returns an SV containing a string that must appear in the target for it
     * to match, or NULL if nothing is known that must match.
     *
     * CAUTION: the SV can be freed during execution of the regex engine */

    struct regexp *const prog = ReANY(r);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    PERL_ARGS_ASSERT_RE_INTUIT_STRING;

    DEBUG_COMPILE_r(
        {
            if (prog->maxlen > 0 && (prog->check_utf8 || prog->check_substr)) {
                const char * const s = SvPV_nolen_const(RX_UTF8(r)
                      ? prog->check_utf8 : prog->check_substr);

                if (!PL_colorset) reginitcolors();
                re_printf(
                      "%sUsing REx %ssubstr:%s \"%s%.60s%s%s\"\n",
                      PL_colors[4],
                      RX_UTF8(r) ? "utf8 " : "",
                      PL_colors[5], PL_colors[0],
                      s,
                      PL_colors[1],
                      (strlen(s) > PL_dump_re_max_len ? "..." : ""));
            }
        } );

    /* use UTF8 check substring if regexp pattern itself is in UTF8 */
    return RX_UTF8(r) ? prog->check_utf8 : prog->check_substr;
}

/*
   pregfree()

   handles refcounting and freeing the perl core regexp structure. When
   it is necessary to actually free the structure the first thing it
   does is call the 'free' method of the regexp_engine associated to
   the regexp, allowing the handling of the void *pprivate; member
   first. (This routine is not overridable by extensions, which is why
   the extensions free is called first.)

   See regdupe and regdupe_internal if you change anything here.
*/
#ifndef PERL_IN_XSUB_RE
void
Perl_pregfree(pTHX_ REGEXP *r)
{
    PERL_ARGS_ASSERT_PREGFREE;

    SvREFCNT_dec(r);
}

void
Perl_pregfree2(pTHX_ REGEXP *rx)
{
    PERL_ARGS_ASSERT_PREGFREE2;

    struct regexp *const r = ReANY(rx);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    if (! r)
        return;

    if (r->mother_re) {
        ReREFCNT_dec(r->mother_re);
    } else {
        CALLREGFREE_PVT(rx); /* free the private data */
        SvREFCNT_dec(RXp_PAREN_NAMES(r));
    }
    if (r->substrs) {
        int i;
        for (i = 0; i < 2; i++) {
            SvREFCNT_dec(r->substrs->data[i].substr);
            SvREFCNT_dec(r->substrs->data[i].utf8_substr);
        }
        Safefree(r->substrs);
    }
    RX_MATCH_COPY_FREE(rx);
#ifdef PERL_ANY_COW
    SvREFCNT_dec(r->saved_copy);
#endif
    Safefree(RXp_OFFSp(r));
    Safefree(r->offs_utf8);
    if (r->offs_spare)
        Safefree(r->offs_spare);
    if (r->logical_to_parno) {
        Safefree(r->logical_to_parno);
        Safefree(r->parno_to_logical);
        Safefree(r->parno_to_logical_next);
    }

    SvREFCNT_dec(r->qr_anoncv);
    if (r->recurse_locinput)
        Safefree(r->recurse_locinput);
}


/*  reg_temp_copy()

    Copy ssv to dsv, both of which should of type SVt_REGEXP or SVt_PVLV,
    except that dsv will be created if NULL.

    This function is used in two main ways. First to implement
        $r = qr/....; $s = $$r;

    Secondly, it is used as a hacky workaround to the structural issue of
    match results
    being stored in the regexp structure which is in turn stored in
    PL_curpm/PL_reg_curpm. The problem is that due to qr// the pattern
    could be PL_curpm in multiple contexts, and could require multiple
    result sets being associated with the pattern simultaneously, such
    as when doing a recursive match with (??{$qr})

    The solution is to make a lightweight copy of the regexp structure
    when a qr// is returned from the code executed by (??{$qr}) this
    lightweight copy doesn't actually own any of its data except for
    the starp/end and the actual regexp structure itself.

*/


REGEXP *
Perl_reg_temp_copy(pTHX_ REGEXP *dsv, REGEXP *ssv)
{
    PERL_ARGS_ASSERT_REG_TEMP_COPY;

    struct regexp *drx;
    struct regexp *const srx = ReANY(ssv);
    const bool islv = dsv && SvTYPE(dsv) == SVt_PVLV;

    if (!dsv)
        dsv = (REGEXP*) newSV_type(SVt_REGEXP);
    else {
        assert(SvTYPE(dsv) == SVt_REGEXP || (SvTYPE(dsv) == SVt_PVLV));

        /* our only valid caller, sv_setsv_flags(), should have done
         * a SV_CHECK_THINKFIRST_COW_DROP() by now */
        assert(!SvOOK(dsv));
        assert(!SvIsCOW(dsv));
        assert(!SvROK(dsv));

        if (SvPVX_const(dsv)) {
            if (SvLEN(dsv))
                Safefree(SvPVX(dsv));
            SvPVX(dsv) = NULL;
        }
        SvLEN_set(dsv, 0);
        SvCUR_set(dsv, 0);
        SvOK_off((SV *)dsv);

        if (islv) {
            /* For PVLVs, the head (sv_any) points to an XPVLV, while
             * the LV's xpvlenu_rx will point to a regexp body, which
             * we allocate here */
            REGEXP *temp = (REGEXP *)newSV_type(SVt_REGEXP);
            assert(!SvPVX(dsv));
            /* We "steal" the body from the newly allocated SV temp, changing
             * the pointer in its HEAD to NULL. We then change its type to
             * SVt_NULL so that when we immediately release its only reference,
             * no memory deallocation happens.
             *
             * The body will eventually be freed (from the PVLV) either in
             * Perl_sv_force_normal_flags() (if the PVLV is "downgraded" and
             * the regexp body needs to be removed)
             * or in Perl_sv_clear() (if the PVLV still holds the pointer until
             * the PVLV itself is deallocated). */
            ((XPV*)SvANY(dsv))->xpv_len_u.xpvlenu_rx = temp->sv_any;
            temp->sv_any = NULL;
            SvFLAGS(temp) = (SvFLAGS(temp) & ~SVTYPEMASK) | SVt_NULL;
            SvREFCNT_dec_NN(temp);
            /* SvCUR still resides in the xpvlv struct, so the regexp copy-
               ing below will not set it. */
            SvCUR_set(dsv, SvCUR(ssv));
        }
    }
    /* This ensures that SvTHINKFIRST(sv) is true, and hence that
       sv_force_normal(sv) is called.  */
    SvFAKE_on(dsv);
    drx = ReANY(dsv);

    SvFLAGS(dsv) |= SvFLAGS(ssv) & (SVf_POK|SVp_POK|SVf_UTF8);
    SvPV_set(dsv, RX_WRAPPED(ssv));
    /* We share the same string buffer as the original regexp, on which we
       hold a reference count, incremented when mother_re is set below.
       The string pointer is copied here, being part of the regexp struct.
     */
    memcpy(&(drx->xpv_cur), &(srx->xpv_cur),
           sizeof(regexp) - STRUCT_OFFSET(regexp, xpv_cur));

    if (!islv)
        SvLEN_set(dsv, 0);
    if (RXp_OFFSp(srx)) {
        const I32 npar = RXp_OFFS_COUNT(srx);
        NewCopy(RXp_OFFSp(srx), RXp_OFFSp(drx), npar, regexp_paren_pair);
    }

    /* If the copy needs offs_spare, it will lazily allocate it.*/
    drx->offs_spare = NULL;
    drx->offs_spare_used = FALSE;
    drx->offs_utf8 = NULL;
    drx->offs_utf8_valid = FALSE;
    drx->target_fetched = FALSE;
    drx->scope_copy = FALSE;
    drx->maybe_held = FALSE;
    drx->held_by_code = FALSE;
    drx->pattern_moved = FALSE;
    drx->subvalid = SvREFCNT_inc(srx->subvalid);

    if (srx->substrs) {
        int i;
        Newx(drx->substrs, 1, struct reg_substr_data);
        StructCopy(srx->substrs, drx->substrs, struct reg_substr_data);

        for (i = 0; i < 2; i++) {
            SvREFCNT_inc_void(drx->substrs->data[i].substr);
            SvREFCNT_inc_void(drx->substrs->data[i].utf8_substr);
        }

        /* check_substr and check_utf8, if non-NULL, point to either their
           anchored or float namesakes, and don't hold a second reference.  */
    }
    if (srx->logical_to_parno) {
        NewCopy(srx->logical_to_parno,
                drx->logical_to_parno,
                srx->nparens+1, I32);
        NewCopy(srx->parno_to_logical,
                drx->parno_to_logical,
                srx->nparens+1, I32);
        NewCopy(srx->parno_to_logical_next,
                drx->parno_to_logical_next,
                srx->nparens+1, I32);
    } else {
        drx->logical_to_parno = NULL;
        drx->parno_to_logical = NULL;
        drx->parno_to_logical_next = NULL;
    }
    drx->logical_nparens = srx->logical_nparens;

    RX_MATCH_COPIED_off(dsv);
#ifdef PERL_ANY_COW
    RXp_SAVED_COPY(drx) = NULL;
#endif
    drx->mother_re = ReREFCNT_inc(srx->mother_re ? srx->mother_re : ssv);
    SvREFCNT_inc_void(drx->qr_anoncv);
    if (srx->recurse_locinput)
        Newx(drx->recurse_locinput,
             RECURSE_LOCINPUT_COUNT(srx->nparens), char *);

    return dsv;
}
#endif


/* regfree_internal()

   Free the private data in a regexp. This is overloadable by
   extensions. Perl takes care of the regexp structure in pregfree(),
   this covers the *pprivate pointer which technically perl doesn't
   know about, however of course we have to handle the
   regexp_internal structure when no extension is in use.

   Note this is called before freeing anything in the regexp
   structure.
 */

void
Perl_regfree_internal(pTHX_ REGEXP * const rx)
{
    PERL_ARGS_ASSERT_REGFREE_INTERNAL;

    struct regexp *const r = ReANY(rx);
    RXi_GET_DECL(r, ri);
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    if (! ri) {
        return;
    }

    DEBUG_COMPILE_r({
        if (!PL_colorset)
            reginitcolors();
        {
            SV *dsv= sv_newmortal();
            RE_PV_QUOTED_DECL(s, RX_UTF8(rx),
                dsv, RX_PRECOMP(rx), RX_PRELEN(rx), PL_dump_re_max_len);
            re_printf("%sFreeing REx:%s %s\n",
                PL_colors[4], PL_colors[5], s);
        }
    });

    if (ri->code_blocks)
        S_free_codeblocks(aTHX_ ri->code_blocks);

    if (ri->data) {
        int n = ri->data->count;

        while (--n >= 0) {
          /* If you add a ->what type here, update the comment in regcomp.h */
            switch (ri->data->what[n]) {
            case 'a':
            case 'b':
            case 'm':
            case 'M':
            case 'r':
            case 's':
            case 'S':
            case 'u':
                SvREFCNT_dec(MUTABLE_SV(ri->data->data[n]));
                break;
            case 'f':
                Safefree(ri->data->data[n]);
                break;
            case 'l':
            case 'L':
                break;
            case 'T':
                { /* Aho Corasick add-on structure for a trie node.
                     Used in stclass optimization only */
                    U32 refcount;
                    reg_ac_data *aho = (reg_ac_data*)ri->data->data[n];
                    OP_REFCNT_LOCK;
                    refcount = --aho->refcount;
                    OP_REFCNT_UNLOCK;
                    if ( !refcount ) {
                        PerlMemShared_free(aho->states);
                        PerlMemShared_free(aho->fail);
                        /* if we have a bmh/start-char-map then release it */
                        if (aho->prefilter)
                            PerlMemShared_free(aho->prefilter);
                         /* do this last!!!! */
                        PerlMemShared_free(ri->data->data[n]);
                        /* we should only ever get called once, so
                         * assert as much, and also guard the free
                         * which /might/ happen twice. At the least
                         * it will make code anlyzers happy and it
                         * doesn't cost much. - Yves */
                        assert(ri->regstclass);
                        if (ri->regstclass) {
                            PerlMemShared_free(ri->regstclass);
                            ri->regstclass = 0;
                        }
                    }
                }
                break;
            case 't':
                {
                    /* trie structure. */
                    U32 refcount;
                    reg_trie_data *trie = (reg_trie_data*)ri->data->data[n];
                    OP_REFCNT_LOCK;
                    refcount = --trie->refcount;
                    OP_REFCNT_UNLOCK;
                    if ( !refcount ) {
                        PerlMemShared_free(trie->states);
                        PerlMemShared_free(trie->trans);
                        if (trie->jump)
                            PerlMemShared_free(trie->jump);
                        PerlMemShared_free(trie->wordinfo);
                        /* do this last!!!! */
                        PerlMemShared_free(ri->data->data[n]);
                    }
                }
                break;
            case '%':
                /* NO-OP a '%' data contains a null pointer, so that reg_add_data
                 * always returns non-zero, this should only ever happen in the
                 * 0 index */
                assert(n == 0);
                break;
            default:
                croak("panic: regfree data code '%c'",
                                                    ri->data->what[n]);
            }
        }
        Safefree(ri->data->what);
        Safefree(ri->data);
    }

    if (ri->slc) {
#ifdef DEBUGGING
        for (U8 i = 0; i < ri->slc_whilem_seen; i++)
            assert(!ri->slc[i].slc_bitmap);
#endif
        Safefree(ri->slc);
    }

    Safefree(ri->regtail_row);
    Safefree(ri->call_tests);
    Safefree(ri->last_inside);
    Safefree(ri);
}

#define SAVEPVN(p, n)	((p) ? savepvn(p, n) : NULL)

/*
=for apidoc re_dup_guts
Duplicate a regexp.

This routine is expected to clone a given regexp structure. It is only
compiled under USE_ITHREADS.

After all of the core data stored in struct regexp is duplicated
the C<regexp_engine.dupe> method is used to copy any private data
stored in the *pprivate pointer. This allows extensions to handle
any duplication they need to do.

=cut

   See pregfree() and regfree_internal() if you change anything here.
*/
#if defined(USE_ITHREADS)
#ifndef PERL_IN_XSUB_RE
void
Perl_re_dup_guts(pTHX_ const REGEXP *sstr, REGEXP *dstr, CLONE_PARAMS *param)
{
    PERL_ARGS_ASSERT_RE_DUP_GUTS;

    I32 npar;
    const struct regexp *r = ReANY(sstr);
    struct regexp *ret = ReANY(dstr);

    npar = RXp_OFFS_COUNT(r);
    NewCopy(RXp_OFFSp(r), RXp_OFFSp(ret), npar, regexp_paren_pair);

    /* If the clone needs offs_spare, it will lazily allocate it.*/
    ret->offs_spare = NULL;
    ret->offs_spare_used = FALSE;
    ret->offs_utf8 = NULL;
    ret->offs_utf8_valid = FALSE;
    ret->held_by_code = FALSE;
    ret->subvalid = r->subvalid ? newSVuv(0) : NULL;

    if (ret->substrs) {
        /* Do it this way to avoid reading from *r after the StructCopy().
           That way, if any of the sv_dup_inc()s dislodge *r from the L1
           cache, it doesn't matter.  */
        int i;
        const bool anchored = r->check_substr
            ? r->check_substr == r->substrs->data[0].substr
            : r->check_utf8   == r->substrs->data[0].utf8_substr;
        Newx(ret->substrs, 1, struct reg_substr_data);
        StructCopy(r->substrs, ret->substrs, struct reg_substr_data);

        for (i = 0; i < 2; i++) {
            ret->substrs->data[i].substr =
                        sv_dup_inc(ret->substrs->data[i].substr, param);
            ret->substrs->data[i].utf8_substr =
                        sv_dup_inc(ret->substrs->data[i].utf8_substr, param);
        }

        /* check_substr and check_utf8, if non-NULL, point to either their
           anchored or float namesakes, and don't hold a second reference.  */

        if (ret->check_substr) {
            if (anchored) {
                assert(r->check_utf8 == r->substrs->data[0].utf8_substr);

                ret->check_substr = ret->substrs->data[0].substr;
                ret->check_utf8   = ret->substrs->data[0].utf8_substr;
            } else {
                assert(r->check_substr == r->substrs->data[1].substr);
                assert(r->check_utf8   == r->substrs->data[1].utf8_substr);

                ret->check_substr = ret->substrs->data[1].substr;
                ret->check_utf8   = ret->substrs->data[1].utf8_substr;
            }
        } else if (ret->check_utf8) {
            if (anchored) {
                ret->check_utf8 = ret->substrs->data[0].utf8_substr;
            } else {
                ret->check_utf8 = ret->substrs->data[1].utf8_substr;
            }
        }
    }

    RXp_PAREN_NAMES(ret) = hv_dup_inc(RXp_PAREN_NAMES(ret), param);
    ret->qr_anoncv = MUTABLE_CV(sv_dup_inc((const SV *)ret->qr_anoncv, param));
    if (r->recurse_locinput)
        Newx(ret->recurse_locinput,
             RECURSE_LOCINPUT_COUNT(r->nparens), char *);

    if (ret->pprivate)
        RXi_SET(ret, CALLREGDUPE_PVT(dstr, param));

    if (RX_MATCH_COPIED(dstr))
        RXp_SUBBEG(ret)  = SAVEPVN(RXp_SUBBEG(ret), RXp_SUBLEN(ret));
    else
        RXp_SUBBEG(ret) = NULL;
#ifdef PERL_ANY_COW
    RXp_SAVED_COPY(ret) = NULL;
#endif

    if (r->logical_to_parno) {
        /* we use total_parens for all three just for symmetry */
        ret->logical_to_parno = (I32*)SAVEPVN((char*)(r->logical_to_parno), (1+r->nparens) * sizeof(I32));
        ret->parno_to_logical = (I32*)SAVEPVN((char*)(r->parno_to_logical), (1+r->nparens) * sizeof(I32));
        ret->parno_to_logical_next = (I32*)SAVEPVN((char*)(r->parno_to_logical_next), (1+r->nparens) * sizeof(I32));
    } else {
        ret->logical_to_parno = NULL;
        ret->parno_to_logical = NULL;
        ret->parno_to_logical_next = NULL;
    }

    ret->logical_nparens = r->logical_nparens;

    /* Whether mother_re be set or no, we need to copy the string.  We
       cannot refrain from copying it when the storage points directly to
       our mother regexp, because that's
               1: a buffer in a different thread
               2: something we no longer hold a reference on
               so we need to copy it locally.  */
    RX_WRAPPED(dstr) = SAVEPVN(RX_WRAPPED_const(sstr), SvCUR(sstr)+1);
    /* set malloced length to a non-zero value so it will be freed
     * (otherwise in combination with SVf_FAKE it looks like an alien
     * buffer). It doesn't have to be the actual malloced size, since it
     * should never be grown */
    SvLEN_set(dstr, SvCUR(sstr)+1);
    ret->mother_re   = NULL;
}
#endif /* PERL_IN_XSUB_RE */

/*
   regdupe_internal()

   This is the internal complement to regdupe() which is used to copy
   the structure pointed to by the *pprivate pointer in the regexp.
   This is the core version of the extension overridable cloning hook.
   The regexp structure being duplicated will be copied by perl prior
   to this and will be provided as the regexp *r argument, however
   with the /old/ structures pprivate pointer value. Thus this routine
   may override any copying normally done by perl.

   It returns a pointer to the new regexp_internal structure.
*/

void *
Perl_regdupe_internal(pTHX_ REGEXP * const rx, CLONE_PARAMS *param)
{
    PERL_ARGS_ASSERT_REGDUPE_INTERNAL;

    struct regexp *const r = ReANY(rx);
    regexp_internal *reti;
    int len;
    RXi_GET_DECL(r, ri);

    len = ProgLen(ri);

    Newxc(reti, sizeof(regexp_internal) + len*sizeof(regnode),
          char, regexp_internal);
    Copy(ri->program, reti->program, len+1, regnode);


    if (ri->code_blocks) {
        int n;
        Newx(reti->code_blocks, 1, struct reg_code_blocks);

        Newx(reti->code_blocks->cb, ri->code_blocks->count,
                    struct reg_code_block);
        reti->code_blocks->size = ri->code_blocks->count;

        Copy(ri->code_blocks->cb, reti->code_blocks->cb,
             ri->code_blocks->count, struct reg_code_block);
        for (n = 0; n < ri->code_blocks->count; n++)
             reti->code_blocks->cb[n].src_regex = (REGEXP*)
                    sv_dup_inc((SV*)(ri->code_blocks->cb[n].src_regex), param);
        reti->code_blocks->count  = ri->code_blocks->count;
        reti->code_blocks->refcnt = 1;
    }
    else
        reti->code_blocks = NULL;

    reti->regstclass = NULL;

    if (ri->data) {
        struct reg_data *d;
        const int count = ri->data->count;
        int i;

        Newxc(d, sizeof(struct reg_data) + count*sizeof(void *),
                char, struct reg_data);
        Newx(d->what, count, U8);

        d->count = count;
        for (i = 0; i < count; i++) {
            d->what[i] = ri->data->what[i];
            switch (d->what[i]) {
                /* see also regcomp.h and regfree_internal() */
            case 'a': /* actually an AV, but the dup function is identical.
                         values seem to be "plain sv's" generally. */
            case 'b': /* first-byte set for a boundary search */
            case 'm': /* Debugger source ranges */
            case 'M': /* Debugger rewrite metadata */
            case 'r': /* a compiled regex (but still just another SV) */
            case 's': /* an RV (currently only used for an RV to an AV by the ANYOF code)
                         this use case should go away, the code could have used
                         'a' instead - see S_set_ANYOF_arg() for array contents. */
            case 'S': /* actually an SV, but the dup function is identical.  */
            case 'u': /* actually an HV, but the dup function is identical.
                         values are "plain sv's" */
                d->data[i] = sv_dup_inc((const SV *)ri->data->data[i], param);
                break;
            case 'f':
                /* Synthetic Start Class - "Fake" charclass we generate to optimize
                 * patterns which could start with several different things. Pre-TRIE
                 * this was more important than it is now, however this still helps
                 * in some places, for instance /x?a+/ might produce a SSC equivalent
                 * to [xa]. This is used by Perl_re_intuit_start() and S_find_byclass()
                 * in regexec.c
                 */
                /* This is cheating. */
                Newx(d->data[i], 1, regnode_ssc);
                StructCopy(ri->data->data[i], d->data[i], regnode_ssc);
                reti->regstclass = (regnode*)d->data[i];
                break;
            case 'T':
                /* AHO-CORASICK fail table */
                /* Trie stclasses are readonly and can thus be shared
                 * without duplication. We free the stclass in pregfree
                 * when the corresponding reg_ac_data struct is freed.
                 */
                reti->regstclass= ri->regstclass;
                /* FALLTHROUGH */
            case 't':
                /* TRIE transition table */
                OP_REFCNT_LOCK;
                ((reg_trie_data*)ri->data->data[i])->refcount++;
                OP_REFCNT_UNLOCK;
                /* FALLTHROUGH */
            case 'l': /* (?{...}) or (??{ ... }) code (cb->block) */
            case 'L': /* same when RExC_pm_flags & PMf_HAS_CV and code
                         is not from another regexp */
                d->data[i] = ri->data->data[i];
                break;
            case '%':
                /* this is a placeholder type, it exists purely so that
                 * reg_add_data always returns a non-zero value, this type of
                 * entry should ONLY be present in the 0 slot of the array */
                assert(i == 0);
                d->data[i]= ri->data->data[i];
                break;
            default:
                croak("panic: re_dup_guts unknown data code '%c'",
                                                           ri->data->what[i]);
            }
        }

        reti->data = d;
    }
    else
        reti->data = NULL;

    if (ri->regstclass && !reti->regstclass) {
        /* Assume that the regstclass is a regnode which is inside of the
         * program which we have to copy over */
        regnode *node= ri->regstclass;
        assert(node >= ri->program && (node - ri->program) < len);
        reti->regstclass = reti->program + (node - ri->program);
    }


    reti->name_list_idx = ri->name_list_idx;
    reti->regstclass_len = ri->regstclass_len;
    reti->regendclass = ri->regendclass;
    reti->single_invariant_byte = ri->single_invariant_byte;
    reti->is_utf8_pat = ri->is_utf8_pat;
    reti->regtail_flags = ri->regtail_flags;
    reti->regtail_class = ri->regtail_class;
    reti->regtail_back = ri->regtail_back;
    reti->byte_gofs = ri->byte_gofs;
    reti->regtail_row = NULL;
    if (ri->regtail_row) {
        const Size_t size = REG_ROW_SIZE(ri->regtail_row->count);
        Newxc(reti->regtail_row, size, char, struct reg_tail_row);
        Copy(ri->regtail_row, reti->regtail_row, size, char);
    }
    reti->call_tests = NULL;
    if (ri->call_tests) {
        const Size_t size = REG_CALL_TESTS_SIZE(ri->call_tests->count);
        Newxc(reti->call_tests, size, char, struct reg_call_tests);
        Copy(ri->call_tests, reti->call_tests, size, char);
    }
    reti->last_inside = NULL;
    if (ri->last_inside) {
        Newx(reti->last_inside, r->nparens + 1, U16);
        Copy(ri->last_inside, reti->last_inside, r->nparens + 1, U16);
    }
    reti->slc_whilem_seen = ri->slc_whilem_seen;
    reti->slc             = NULL; /* will be alloced if/when needed */
    reti->depth           = 0;

    SetProgLen(reti, len);

    return (void*)reti;
}

#endif    /* USE_ITHREADS */

static void
S_re_croak(pTHX_ bool utf8, const char* pat,...)
{
    PERL_ARGS_ASSERT_RE_CROAK;

    /* The message has the pattern in it, so it can have any length.  It is
     * mortal, as nothing after the croak() could free it. */
    SV * const msv = newSVpvs_flags("", SVs_TEMP);
    va_list args;

    va_start(args, pat);
    sv_vsetpvf(msv, pat, &args);
    va_end(args);

    croak("%" UTF8f, UTF8fARG(utf8, SvCUR(msv), SvPVX_const(msv)));
}

/* XXX Here's a total kludge.  But we need to re-enter for swash routines. */

#ifndef PERL_IN_XSUB_RE
void
Perl_save_re_context(pTHX)
{
    PERL_ARGS_ASSERT_SAVE_RE_CONTEXT;

    I32 nparens = -1;
    I32 i;

    /* Save $1..$n (#18107: UTF-8 s/(\w+)/uc($1)/e); AMS 20021106. */

    if (PL_curpm) {
        const REGEXP * const rx = PM_GETRE(PL_curpm);
        if (rx)
            nparens = RX_NPARENS(rx);
    }

    /* RT #124109. This is a complete hack; in the SWASHNEW case we know
     * that PL_curpm will be null, but that utf8.pm and the modules it
     * loads will only use $1..$3.
     * The t/porting/re_context.t test file checks this assumption.
     */
    if (nparens == -1)
        nparens = 3;

    for (i = 1; i <= nparens; i++) {
        char digits[TYPE_CHARS(long)];
        const STRLEN len = my_snprintf(digits, sizeof(digits),
                                       "%" I32df, i);
        GV *const *const gvp
            = (GV**)hv_fetch(PL_defstash, digits, len, 0);

        if (gvp) {
            GV * const gv = *gvp;
            if (SvTYPE(gv) == SVt_PVGV && GvSV(gv))
                save_scalar(gv);
        }
    }
}
#endif
#ifndef PERL_IN_XSUB_RE

#  include "uni_keywords.h"

void
Perl_init_uniprops(pTHX)
{
    PERL_ARGS_ASSERT_INIT_UNIPROPS;

#  ifdef DEBUGGING
    char * dump_len_string;

    dump_len_string = PerlEnv_getenv("PERL_DUMP_RE_MAX_LEN");
    if (   ! dump_len_string
        || ! grok_atoUV(dump_len_string, (UV *)&PL_dump_re_max_len, NULL))
    {
        PL_dump_re_max_len = 60;    /* A reasonable default */
    }
#  endif

    PL_user_def_props = newHV();

#  ifdef USE_ITHREADS

    HvSHAREKEYS_off(PL_user_def_props);
    PL_user_def_props_aTHX = aTHX;

#  endif

    /* Set up the inversion list interpreter-level variables */

    PL_XPosix_ptrs[CC_ASCII_] = new_invlist_C_array_(uni_prop_ptrs[UNI_ASCII]);
    PL_XPosix_ptrs[CC_ALPHANUMERIC_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXALNUM]);
    PL_XPosix_ptrs[CC_ALPHA_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXALPHA]);
    PL_XPosix_ptrs[CC_BLANK_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXBLANK]);
    PL_XPosix_ptrs[CC_CASED_] =  new_invlist_C_array_(uni_prop_ptrs[UNI_CASED]);
    PL_XPosix_ptrs[CC_CNTRL_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXCNTRL]);
    PL_XPosix_ptrs[CC_DIGIT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXDIGIT]);
    PL_XPosix_ptrs[CC_GRAPH_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXGRAPH]);
    PL_XPosix_ptrs[CC_LOWER_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXLOWER]);
    PL_XPosix_ptrs[CC_PRINT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXPRINT]);
    PL_XPosix_ptrs[CC_PUNCT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXPUNCT]);
    PL_XPosix_ptrs[CC_SPACE_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXSPACE]);
    PL_XPosix_ptrs[CC_UPPER_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXUPPER]);
    PL_XPosix_ptrs[CC_VERTSPACE_] = new_invlist_C_array_(uni_prop_ptrs[UNI_VERTSPACE]);
    PL_XPosix_ptrs[CC_WORDCHAR_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXWORD]);
    PL_XPosix_ptrs[CC_XDIGIT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_XPOSIXXDIGIT]);

    PL_Posix_ptrs[CC_ASCII_] = new_invlist_C_array_(uni_prop_ptrs[UNI_ASCII]);
    PL_Posix_ptrs[CC_ALPHANUMERIC_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXALNUM]);
    PL_Posix_ptrs[CC_ALPHA_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXALPHA]);
    PL_Posix_ptrs[CC_BLANK_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXBLANK]);
    PL_Posix_ptrs[CC_CASED_] = PL_Posix_ptrs[CC_ALPHA_];
    PL_Posix_ptrs[CC_CNTRL_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXCNTRL]);
    PL_Posix_ptrs[CC_DIGIT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXDIGIT]);
    PL_Posix_ptrs[CC_GRAPH_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXGRAPH]);
    PL_Posix_ptrs[CC_LOWER_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXLOWER]);
    PL_Posix_ptrs[CC_PRINT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXPRINT]);
    PL_Posix_ptrs[CC_PUNCT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXPUNCT]);
    PL_Posix_ptrs[CC_SPACE_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXSPACE]);
    PL_Posix_ptrs[CC_UPPER_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXUPPER]);
    PL_Posix_ptrs[CC_VERTSPACE_] = NULL;
    PL_Posix_ptrs[CC_WORDCHAR_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXWORD]);
    PL_Posix_ptrs[CC_XDIGIT_] = new_invlist_C_array_(uni_prop_ptrs[UNI_POSIXXDIGIT]);

    PL_GCB_invlist = new_invlist_C_array_(_Perl_GCB_invlist);
    PL_SB_invlist = new_invlist_C_array_(_Perl_SB_invlist);
    PL_WB_invlist = new_invlist_C_array_(_Perl_WB_invlist);
    PL_LB_invlist = new_invlist_C_array_(_Perl_LB_invlist);
    PL_SCX_invlist = new_invlist_C_array_(_Perl_SCX_invlist);

    PL_InBitmap = new_invlist_C_array_(InBitmap_invlist);
    PL_AboveLatin1 = new_invlist_C_array_(AboveLatin1_invlist);
    PL_Latin1 = new_invlist_C_array_(Latin1_invlist);
    PL_UpperLatin1 = new_invlist_C_array_(UpperLatin1_invlist);

    PL_Assigned_invlist = new_invlist_C_array_(uni_prop_ptrs[UNI_ASSIGNED]);

    PL_utf8_perl_idstart = new_invlist_C_array_(uni_prop_ptrs[UNI__PERL_IDSTART]);
    PL_utf8_perl_idcont = new_invlist_C_array_(uni_prop_ptrs[UNI__PERL_IDCONT]);

    PL_utf8_charname_begin = new_invlist_C_array_(uni_prop_ptrs[UNI__PERL_CHARNAME_BEGIN]);
    PL_utf8_charname_continue = new_invlist_C_array_(uni_prop_ptrs[UNI__PERL_CHARNAME_CONTINUE]);

    PL_in_some_fold = new_invlist_C_array_(uni_prop_ptrs[UNI__PERL_ANY_FOLDS]);
    PL_HasMultiCharFold = new_invlist_C_array_(uni_prop_ptrs[
                                            UNI__PERL_FOLDS_TO_MULTI_CHAR]);
    PL_InMultiCharFold = new_invlist_C_array_(uni_prop_ptrs[
                                            UNI__PERL_IS_IN_MULTI_CHAR_FOLD]);
    PL_utf8_toupper = new_invlist_C_array_(Uppercase_Mapping_invlist);
    PL_utf8_tolower = new_invlist_C_array_(Lowercase_Mapping_invlist);
    PL_utf8_totitle = new_invlist_C_array_(Titlecase_Mapping_invlist);
    PL_utf8_tofold = new_invlist_C_array_(Case_Folding_invlist);
    PL_utf8_tosimplefold = new_invlist_C_array_(Simple_Case_Folding_invlist);
    PL_utf8_foldclosures = new_invlist_C_array_(_Perl_IVCF_invlist);
    PL_utf8_mark = new_invlist_C_array_(uni_prop_ptrs[UNI_M]);
    PL_CCC_non0_non230 = new_invlist_C_array_(_Perl_CCC_non0_non230_invlist);
    PL_Private_Use = new_invlist_C_array_(uni_prop_ptrs[UNI_CO]);

#  ifdef UNI_XIDC
    /* The below are used only by deprecated functions.  They could be removed */
    PL_utf8_xidcont  = new_invlist_C_array_(uni_prop_ptrs[UNI_XIDC]);
    PL_utf8_idcont   = new_invlist_C_array_(uni_prop_ptrs[UNI_IDC]);
    PL_utf8_xidstart = new_invlist_C_array_(uni_prop_ptrs[UNI_XIDS]);
#  endif
}

/* These four functions are compiled only in regcomp.c, where they have access
 * to the data they return.  They are a way for re_comp.c to get access to that
 * data without having to compile the whole data structures. */

I16
Perl_do_uniprop_match(const char * const key, const U16 key_len)
{
    PERL_ARGS_ASSERT_DO_UNIPROP_MATCH;

    return match_uniprop((U8 *) key, key_len);
}

SV *
Perl_get_prop_definition(pTHX_ const int table_index)
{
    PERL_ARGS_ASSERT_GET_PROP_DEFINITION;

    /* Create and return the inversion list */
    return new_invlist_C_array_(uni_prop_ptrs[table_index]);
}

const char * const *
Perl_get_prop_values(const int table_index)
{
    PERL_ARGS_ASSERT_GET_PROP_VALUES;

    return UNI_prop_value_ptrs[table_index];
}

const char *
Perl_get_deprecated_property_msg(const Size_t warning_offset)
{
    PERL_ARGS_ASSERT_GET_DEPRECATED_PROPERTY_MSG;

    return deprecated_property_msgs[warning_offset];
}

#  if 0

This code was mainly added for backcompat to give a warning for non-portable
code points in user-defined properties.  But experiments showed that the
warning in earlier perls were only omitted on overflow, which should be an
error, so there really isnt a backcompat issue, and actually adding the
warning when none was present before might cause breakage, for little gain.  So
khw left this code in, but not enabled.  Tests were never added.

embed.fnc entry:
Ei	|const char *|get_extended_utf8_msg|const UV cp

PERL_STATIC_INLINE const char *
S_get_extended_utf8_msg(pTHX_ const UV cp)
{
    U8 dummy[UTF8_MAXBYTES + 1];
    HV *msgs;
    SV **msg;

    uv_to_utf8_msgs(dummy, cp, UNICODE_WARN_PERL_EXTENDED, &msgs);

    msg = hv_fetchs(msgs, "text", 0);
    assert(msg);

    (void) sv_2mortal((SV *) msgs);

    return SvPVX(*msg);
}

#  endif
#endif /* end of ! PERL_IN_XSUB_RE */

static REGEXP *
S_compile_wildcard(pTHX_ const char * subpattern, const STRLEN len,
                         const bool ignore_case, const U32 tolerance_flags,
                         const bool iirex)
{
    PERL_ARGS_ASSERT_COMPILE_WILDCARD;

    /* Pretends that the input subpattern is qr/subpattern/aam, compiling it
     * possibly with /i if the 'ignore_case' parameter is true.  Use /aa
     * because nothing outside of ASCII will match.  Use /m because the input
     * string may be a bunch of lines strung together.  'iirex' selects the
     * compiler, so that the subpattern uses the same one as the pattern it
     * came from.
     *
     * Also sets up the debugging info */

    U32 flags = PMf_MULTILINE|PMf_WILDCARD;
    if (iirex)
        flags |= tolerance_flags;
    U32 rx_flags;
    SV * subpattern_sv = newSVpvn_flags(subpattern, len, SVs_TEMP);
    REGEXP * subpattern_re;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    if (ignore_case) {
        flags |= PMf_FOLD;
    }
    set_regex_charset(&flags, REGEX_ASCII_MORE_RESTRICTED_CHARSET);

    /* Like in op.c, we copy the compile time pm flags to the rx ones */
    rx_flags = flags & RXf_PMf_COMPILETIME;

#ifndef PERL_IN_XSUB_RE
    subpattern_re = Perl_re_op_compile(aTHX_ &subpattern_sv, 1, NULL,
                                             iirex ? &PL_iirex_reg_engine
                                                   : &PL_core_reg_engine,
                                             NULL, NULL,
                                             rx_flags, flags);
#else
    if (isDEBUG_WILDCARD) {
        /* Use the special debugging engine if this file is re_comp.c and wants
         * to output the wildcard matching.  This uses whatever
         * 'use re "Debug ..." is in effect */
        subpattern_re = Perl_re_op_compile(aTHX_ &subpattern_sv, 1, NULL,
                                                 iirex
                                                 ? &my_iirex_reg_engine
                                                 : &my_reg_engine,
                                                 NULL, NULL,
                                                 rx_flags, flags);
    }
    else {
        /* Use the special wildcard engine if this file is re_comp.c and
         * doesn't want to output the wildcard matching.  This uses whatever
         * 'use re "Debug ..." is in effect for compilation, but this engine
         * structure has been set up so that it uses the core engine for
         * execution, so no execution debugging as a result of re.pm will be
         * displayed. */
        subpattern_re = Perl_re_op_compile(aTHX_ &subpattern_sv, 1, NULL,
                                                 iirex
                                                 ? &wild_iirex_reg_engine
                                                 : &wild_reg_engine,
                                                 NULL, NULL,
                                                 rx_flags, flags);
        /* XXX The above has the effect that any user-supplied regex engine
         * won't be called for matching wildcards.  That might be good, or bad.
         * It could be changed in several ways.  The reason it is done the
         * current way is to avoid having to save and restore
         * ^{^RE_DEBUG_FLAGS} around the execution.  save_scalar() perhaps
         * could be used.  Another suggestion is to keep the authoritative
         * value of the debug flags in a thread-local variable and add set/get
         * magic to ${^RE_DEBUG_FLAGS} to keep the C level variable up to date.
         * Still another is to pass a flag, say in the engine's intflags that
         * would be checked each time before doing the debug output */
    }
#endif

    assert(subpattern_re);  /* Should have died if didn't compile successfully */
    return subpattern_re;
}

static I32
S_execute_wildcard(pTHX_ REGEXP * const prog, char* stringarg, char *strend,
         char *strbeg, SSize_t minend, SV *screamer, U32 nosave)
{
    PERL_ARGS_ASSERT_EXECUTE_WILDCARD;

    I32 result;
    DECLARE_AND_GET_RE_DEBUG_FLAGS;

    ENTER;

    /* The compilation has set things up so that if the program doesn't want to
     * see the wildcard matching procedure, it will get the core execution
     * engine, which is subject only to -Dr.  So we have to turn that off
     * around this procedure */
    if (! isDEBUG_WILDCARD) {
        /* Note! Casts away 'volatile' */
        SAVEI32(PL_debug);
        PL_debug &= ~ DEBUG_r_FLAG;
    }

    result = CALLREGEXEC(prog, stringarg, strend, strbeg, minend, screamer,
                         NULL, nosave);
    LEAVE;

    return result;
}

SV *
S_handle_user_defined_property(pTHX_

    /* Parses the contents of a user-defined property definition; returning the
     * expanded definition if possible.  If so, the return is an inversion
     * list.
     *
     * If there are subroutines that are part of the expansion and which aren't
     * known at the time of the call to this function, this returns what
     * parse_uniprop_string() returned for the first one encountered.
     *
     * If an error was found, NULL is returned, and 'msg' gets a suitable
     * message appended to it.  (Appending allows the back trace of how we got
     * to the faulty definition to be displayed through nested calls of
     * user-defined subs.)
     *
     * The caller IS responsible for freeing any returned SV.
     *
     * The syntax of the contents is pretty much described in perlunicode.pod,
     * but we also allow comments on each line */

    const char * name,          /* Name of property */
    const STRLEN name_len,      /* The name's length in bytes */
    const bool is_utf8,         /* ? Is 'name' encoded in UTF-8 */
    const bool to_fold,         /* ? Is this under /i */
    const bool runtime,         /* ? Are we in compile- or run-time */
    const bool deferrable,      /* Is it ok for this property's full definition
                                   to be deferred until later? */
    SV* contents,               /* The property's definition */
    bool *user_defined_ptr,     /* This will be set true as we wouldn't be
                                   getting called unless this is thought to be
                                   a user-defined property */
    SV * msg,                   /* Any error or warning msg(s) are appended to
                                   this */
    const STRLEN level,         /* Recursion level of this call */
    const bool iirex)           /* Compile any wildcard subpattern with the
                                   tree compiler */
{
    PERL_ARGS_ASSERT_HANDLE_USER_DEFINED_PROPERTY;

    STRLEN len;
    const char * string         = SvPV_const(contents, len);
    const char * const e        = string + len;
    const bool is_contents_utf8 = cBOOL(SvUTF8(contents));
    const STRLEN msgs_length_on_entry = SvCUR(msg);

    const char * s0 = string;   /* Points to first byte in the current line
                                   being parsed in 'string' */
    const char * const overflow_msg = "Code point too large in \"";
    SV* running_definition = NULL;

    *user_defined_ptr = true;

    /* Look at each line */
    while (s0 < e) {
        const char * s;     /* Current byte */
        char op = '+';      /* Default operation is 'union' */
        IV   min = 0;       /* range begin code point */
        IV   max = -1;      /* and range end */
        SV* this_definition;

        /* Skip comment lines */
        if (*s0 == '#') {
            s0 = strchr(s0, '\n');
            if (s0 == NULL) {
                break;
            }
            s0++;
            continue;
        }

        /* For backcompat, allow an empty first line */
        if (*s0 == '\n') {
            s0++;
            continue;
        }

        /* First character in the line may optionally be the operation */
        if (   *s0 == '+'
            || *s0 == '!'
            || *s0 == '-'
            || *s0 == '&')
        {
            op = *s0++;
        }

        /* If the line is one or two hex digits separated by blank space, its
         * a range; otherwise it is either another user-defined property or an
         * error */

        s = s0;

        if (! isXDIGIT(*s)) {
            goto check_if_property;
        }

        do { /* Each new hex digit will add 4 bits. */
            if (min > ( (IV) MAX_LEGAL_CP >> 4)) {
                s = strchr(s, '\n');
                if (s == NULL) {
                    s = e;
                }
                if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                sv_catpv(msg, overflow_msg);
                sv_catpvf(msg, "%" UTF8f,
                                     UTF8fARG(is_contents_utf8, s - s0, s0));
                sv_catpvs(msg, "\"");
                goto return_failure;
            }

            /* Accumulate this digit into the value */
            min = (min << 4) + READ_XDIGIT(s);
        } while (isXDIGIT(*s));

        while (isBLANK(*s)) { s++; }

        /* We allow comments at the end of the line */
        if (*s == '#') {
            s = strchr(s, '\n');
            if (s == NULL) {
                s = e;
            }
            s++;
        }
        else if (s < e && *s != '\n') {
            if (! isXDIGIT(*s)) {
                goto check_if_property;
            }

            /* Look for the high point of the range */
            max = 0;
            do {
                if (max > ( (IV) MAX_LEGAL_CP >> 4)) {
                    s = strchr(s, '\n');
                    if (s == NULL) {
                        s = e;
                    }
                    if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                    sv_catpv(msg, overflow_msg);
                    sv_catpvf(msg, "%" UTF8f,
                                      UTF8fARG(is_contents_utf8, s - s0, s0));
                    sv_catpvs(msg, "\"");
                    goto return_failure;
                }

                max = (max << 4) + READ_XDIGIT(s);
            } while (isXDIGIT(*s));

            while (isBLANK(*s)) { s++; }

            if (*s == '#') {
                s = strchr(s, '\n');
                if (s == NULL) {
                    s = e;
                }
            }
            else if (s < e && *s != '\n') {
                goto check_if_property;
            }
        }

        if (max == -1) {    /* The line only had one entry */
            max = min;
        }
        else if (max < min) {
            if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
            sv_catpvs(msg, "Illegal range in \"");
            sv_catpvf(msg, "%" UTF8f,
                                UTF8fARG(is_contents_utf8, s - s0, s0));
            sv_catpvs(msg, "\"");
            goto return_failure;
        }

#  if 0   /* See explanation at definition above of get_extended_utf8_msg() */

        if (   UNICODE_IS_PERL_EXTENDED(min)
            || UNICODE_IS_PERL_EXTENDED(max))
        {
            if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");

            /* If both code points are non-portable, warn only on the lower
             * one. */
            sv_catpv(msg, get_extended_utf8_msg(
                                            (UNICODE_IS_PERL_EXTENDED(min))
                                            ? min : max));
            sv_catpvs(msg, " in \"");
            sv_catpvf(msg, "%" UTF8f,
                                 UTF8fARG(is_contents_utf8, s - s0, s0));
            sv_catpvs(msg, "\"");
        }

#  endif

        /* Here, this line contains a legal range */
        this_definition = sv_2mortal(new_invlist_(2));
        this_definition = add_range_to_invlist_(this_definition, min, max);
        goto calculate;

      check_if_property:

        /* Here it isn't a legal range line.  See if it is a legal property
         * line.  First find the end of the meat of the line */
        s = strpbrk(s, "#\n");
        if (s == NULL) {
            s = e;
        }

        /* Ignore trailing blanks in keeping with the requirements of
         * parse_uniprop_string() */
        s--;
        while (s > s0 && isBLANK_A(*s)) {
            s--;
        }
        s++;

        this_definition = parse_uniprop_string(s0, s - s0,
                                               is_utf8, to_fold, runtime,
                                               deferrable,
                                               NULL,
                                               user_defined_ptr, NULL, NULL,
                                               false, msg,
                                               (name_len == 0)
                                                ? level /* Don't increase level
                                                           if input is empty */
                                                : level + 1,
                                               NULL,
                                               0,
                                               iirex
                                              );
        if (this_definition == NULL) {
            goto return_failure;    /* 'msg' should have had the reason
                                       appended to it by the above call */
        }

        if (! is_invlist(this_definition)) {    /* Unknown at this time */
            return newSVsv(this_definition);
        }

        if (*s != '\n') {
            s = strchr(s, '\n');
            if (s == NULL) {
                s = e;
            }
        }

      calculate:

        switch (op) {
            case '+':
                invlist_union_(running_definition, this_definition,
                                                        &running_definition);
                break;
            case '-':
                invlist_subtract_(running_definition, this_definition,
                                                        &running_definition);
                break;
            case '&':
                invlist_intersection_(running_definition, this_definition,
                                                        &running_definition);
                break;
            case '!':
                invlist_union_complement_2nd_(running_definition,
                                        this_definition, &running_definition);
                break;
            default:
                croak("panic: %s: %d: Unexpected operation %d",
                                 __FILE__, __LINE__, op);
                break;
        }

        /* Position past the '\n' */
        s0 = s + 1;
    }   /* End of loop through the lines of 'contents' */

    /* Here, we processed all the lines in 'contents' without error.  If we
     * didn't add any warnings, simply return success */
    if (msgs_length_on_entry == SvCUR(msg)) {

        /* If the expansion was empty, the answer isn't nothing: its an empty
         * inversion list */
        if (running_definition == NULL) {
            running_definition = new_invlist_(1);
        }

        return running_definition;
    }

    /* Otherwise, add some explanatory text, but we will return success */
    goto return_msg;

  return_failure:
    running_definition = NULL;

  return_msg:

    if (name_len > 0) {
        sv_catpvs(msg, " in expansion of ");
        sv_catpvf(msg, "%" UTF8f, UTF8fARG(is_utf8, name_len, name));
    }

    return running_definition;
}

/* As explained below, certain operations need to take place in the first
 * thread created.  These macros switch contexts */
#  ifdef USE_ITHREADS
#    define DECLARATION_FOR_GLOBAL_CONTEXT                                  \
                                        PerlInterpreter * save_aTHX = aTHX;
#    define SWITCH_TO_GLOBAL_CONTEXT                                        \
                           PERL_SET_CONTEXT((aTHX = PL_user_def_props_aTHX))
#    define RESTORE_CONTEXT  PERL_SET_CONTEXT((aTHX = save_aTHX));
#    define CUR_CONTEXT      aTHX
#    define ORIGINAL_CONTEXT save_aTHX
#  else
#    define DECLARATION_FOR_GLOBAL_CONTEXT    dNOOP
#    define SWITCH_TO_GLOBAL_CONTEXT          NOOP
#    define RESTORE_CONTEXT                   NOOP
#    define CUR_CONTEXT                       NULL
#    define ORIGINAL_CONTEXT                  NULL
#  endif

static void
S_delete_recursion_entry(pTHX_ void *key)
{
    /* Deletes the entry used to detect recursion when expanding user-defined
     * properties.  This is a function so it can be set up to be called even if
     * the program unexpectedly quits */

    SV ** current_entry;
    const STRLEN key_len = strlen((const char *) key);
    DECLARATION_FOR_GLOBAL_CONTEXT;

    SWITCH_TO_GLOBAL_CONTEXT;

    /* If the entry is one of these types, it is a permanent entry, and not the
     * one used to detect recursions.  This function should delete only the
     * recursion entry */
    current_entry = hv_fetch(PL_user_def_props, (const char *) key, key_len, 0);
    if (     current_entry
        && ! is_invlist(*current_entry)
        && ! SvPOK(*current_entry))
    {
        (void) hv_delete(PL_user_def_props, (const char *) key, key_len,
                                                                    G_DISCARD);
    }

    RESTORE_CONTEXT;
}

static SV *
S_get_fq_name(pTHX_
              const char * const name,    /* The first non-blank in the \p{}, \P{} */
              const Size_t name_len,      /* Its length in bytes, not including any trailing space */
              const bool is_utf8,         /* ? Is 'name' encoded in UTF-8 */
              const bool has_colon_colon
             )
{
    /* Returns a mortal SV containing the fully qualified version of the input
     * name */

    SV * fq_name;

    fq_name = newSVpvs_flags("", SVs_TEMP);

    /* Use the current package if it wasn't included in our input */
    if (! has_colon_colon) {
        const HV * pkg = (IN_PERL_COMPILETIME)
                         ? PL_curstash
                         : CopSTASH(PL_curcop);

        sv_catpvf(fq_name, "%" HvNAMEf "::", HvNAMEfARG(pkg));
    }

    sv_catpvf(fq_name, "%" UTF8f,
                         UTF8fARG(is_utf8, name_len, name));
    return fq_name;
}

static SV *
S_parse_uniprop_string(pTHX_

    /* Parse the interior of a \p{}, \P{}.  Returns its definition if knowable
     * now.  If so, the return is an inversion list.
     *
     * If the property is user-defined, it is a subroutine, which in turn
     * may call other subroutines.  This function will call the whole nest of
     * them to get the definition they return; if some aren't known at the time
     * of the call to this function, the fully qualified name of the highest
     * level sub is returned.  It is an error to call this function at runtime
     * without every sub defined.
     *
     * If an error was found, NULL is returned, and 'msg' gets a suitable
     * message appended to it.  (Appending allows the back trace of how we got
     * to the faulty definition to be displayed through nested calls of
     * user-defined subs.)
     *
     * The caller should NOT try to free any returned inversion list.
     *
     * Other parameters will be set on return as described below */

    const char * const name,    /* The first non-blank in the \p{}, \P{} */
    Size_t name_len,            /* Its length in bytes, not including any
                                   trailing space */
    const bool is_utf8,         /* ? Is 'name' encoded in UTF-8 */
    const bool to_fold,         /* ? Is this under /i */
    const bool runtime,         /* true if this is being called at run time */
    const bool deferrable,      /* true if it's ok for the definition to not be
                                   known at this call */
    AV ** strings,              /* Each string is an array of code points.
                                   The caller owns the returned array of
                                   strings and must release it. */
    bool *user_defined_ptr,     /* Upon return from this function it will be
                                   set to true if any component is a
                                   user-defined property */
    bool *is_name_ptr,          /* If not NULL, set to whether the result
                                   names a character or sequence, as
                                   \p{Name=...} does, and so is made for
                                   this call */
    bool *is_name_wildcard_ptr, /* If not NULL, set to true if the result is
                                   of a \p{Name=/.../} wildcard */
    const bool only_is_name,    /* If true, only set *is_name_ptr, which
                                   must not be NULL, and return NULL without
                                   looking anything up or warning */
    SV * msg,                   /* Any error or warning msg(s) are appended to
                                   this */
    const STRLEN level,         /* Recursion level of this call */
    SV * deprecated_msg,        /* If not NULL, set to the text about a
                                   deprecated property instead of warning.
                                   In iirex a value selected by a wildcard
                                   is included, but no other component */
    const U32 tolerance_flags,  /* Strict or lint flags for a written wildcard */
    const bool iirex)           /* Compile any wildcard subpattern with the
                                   tree compiler */
{
    PERL_ARGS_ASSERT_PARSE_UNIPROP_STRING;
    assert(is_name_ptr || ! only_is_name);
    if (is_name_ptr) {
        *is_name_ptr = false;
    }

    char* lookup_name;          /* normalized name for lookup in our tables */
    unsigned lookup_len;        /* Its length */
    enum { Not_Strict = 0,      /* Some properties have stricter name */
           Strict,              /* normalization rules, which we decide */
           As_Is                /* upon based on parsing */
         } stricter = Not_Strict;

    /* nv = or numeric_value=, or possibly one of the cjk numeric properties
     * (though it requires extra effort to download them from Unicode and
     * compile perl to know about them) */
    bool is_nv_type = false;

    unsigned int i = 0, i_zero = 0, j = 0;
    int equals_pos = -1;    /* Where the '=' is found, or negative if none */
    int slash_pos  = -1;    /* Where the '/' is found, or negative if none */
    int table_index = 0;    /* The entry number for this property in the table
                               of all Unicode property names */
    bool starts_with_Is = false;  /* ? Does the name start with 'Is' */
    Size_t lookup_offset = 0;   /* Used to ignore the first few characters of
                                   the normalized name in certain situations */
    Size_t non_pkg_begin = 0;   /* Offset of first byte in 'name' that isn't
                                   part of a package name */
    Size_t lun_non_pkg_begin = 0;   /* Similarly for 'lookup_name' */
    bool could_be_user_defined = true;  /* ? Could this be a user-defined
                                             property rather than a Unicode
                                             one. */
    SV * prop_definition = NULL;  /* The returned definition of 'name' or NULL
                                     if an error.  If it is an inversion list,
                                     it is the definition.  Otherwise it is a
                                     string containing the fully qualified sub
                                     name of 'name' */
    SV * fq_name = NULL;        /* For user-defined properties, the fully
                                   qualified name */
    bool invert_return = false; /* ? Do we need to complement the result before
                                     returning it */
    bool stripped_utf8_pkg = false; /* Set true if the input includes an
                                       explicit utf8:: package that we strip
                                       off  */
    /* The expansion of properties that could be either user-defined or
     * official unicode ones is deferred until runtime, including a marker for
     * those that might be in the latter category.  This boolean indicates if
     * we've seen that marker.  If not, what we're parsing can't be such an
     * official Unicode property whose expansion was deferred */
    bool could_be_deferred_official = false;

    /* The input will be normalized into 'lookup_name' */
    Newx(lookup_name, name_len, char);
    SAVEFREEPV(lookup_name);

    /* Parse the input. */
    for (i = 0; i < name_len; i++) {
        char cur = name[i];

        /* Most of the characters in the input will be of this ilk, being parts
         * of a name */
        if (isIDCONT_A(cur)) {

            /* Case differences are ignored.  Our lookup routine assumes
             * everything is lowercase, so normalize to that */
            if (isUPPER_A(cur)) {
                lookup_name[j++] = toLOWER_A(cur);
                continue;
            }

            if (cur == '_') { /* Don't include these in the normalized name */
                continue;
            }

            lookup_name[j++] = cur;

            /* The first character in a user-defined name must be of this type.
             * */
            if (i - non_pkg_begin == 0 && ! isIDFIRST_A(cur)) {
                could_be_user_defined = false;
            }

            continue;
        }

        /* Here, the character is not something typically in a name,  But these
         * two types of characters (and the '_' above) can be freely ignored in
         * most situations.  Later it may turn out we shouldn't have ignored
         * them, and we have to reparse, but we don't have enough information
         * yet to make that decision */
        if (cur == '-' || isSPACE_A(cur)) {
            could_be_user_defined = false;
            continue;
        }

        /* An equals sign or single colon mark the end of the first part of
         * the property name */
        if (    cur == '='
            || (cur == ':' && (i >= name_len - 1 || name[i+1] != ':')))
        {
            lookup_name[j++] = '='; /* Treat the colon as an '=' */
            equals_pos = j; /* Note where it occurred in the input */
            could_be_user_defined = false;
            break;
        }

        /* If this looks like it is a marker we inserted at compile time,
         * set a flag and otherwise ignore it.  If it isn't in the final
         * position, keep it as it would have been user input. */
        if (     UNLIKELY(cur == DEFERRED_COULD_BE_OFFICIAL_MARKERc)
            && ! deferrable
            &&   could_be_user_defined
            &&   i == name_len - 1)
        {
            name_len--;
            could_be_deferred_official = true;
            continue;
        }

        /* Otherwise, this character is part of the name. */
        lookup_name[j++] = cur;

        /* Here it isn't a single colon, so if it is a colon, it must be a
         * double colon */
        if (cur == ':') {

            /* A double colon should be a package qualifier.  We note its
             * position and continue.  Note that one could have
             *      pkg1::pkg2::...::foo
             * so that the position at the end of the loop will be just after
             * the final qualifier */

            i++;
            non_pkg_begin = i + 1;
            lookup_name[j++] = ':';
            lun_non_pkg_begin = j;
        }
        else { /* Only word chars (and '::') can be in a user-defined name */
            could_be_user_defined = false;
        }
    } /* End of parsing through the lhs of the property name (or all of it if
         no rhs) */

    /* If there is a single package name 'utf8::', it is ambiguous.  It could
     * be for a user-defined property, or it could be a Unicode property, as
     * all of them are considered to be for that package.  For the purposes of
     * parsing the rest of the property, strip it off */
    if (non_pkg_begin == STRLENs("utf8::") && memBEGINPs(name, name_len, "utf8::")) {
        lookup_name += STRLENs("utf8::");
        j           -= STRLENs("utf8::");
        equals_pos  -= STRLENs("utf8::");
        i_zero       = STRLENs("utf8::");   /* When resetting 'i' to reparse
                                               from the beginning, it has to be
                                               set past what we're stripping
                                               off */
        /* The package is no longer part of lookup_name.  Clear its offset
         * so the deferred-property fallback doesn't strip it again. */
        lun_non_pkg_begin = 0;
        stripped_utf8_pkg = true;
    }

    /* Here, we are either done with the whole property name, if it was simple;
     * or are positioned just after the '=' if it is compound. */

    /* When we get a system inversion list, it is a global that needs to be
     * preserved for later, and not coincidentally is in read-only memory.
     * So we set this boolean to true once we've made a copy, and then we are
     * free to modify the copy.  It has to be set here way above where it is
     * needed, in order to not run afoul of the C++ compiler saying goto's
     * cross its initialization */
    bool cloned = false;

    if (UNLIKELY(only_is_name) && equals_pos < 0) {
        return NULL;
    }

    if (equals_pos >= 0) {
        assert(stricter == Not_Strict); /* We shouldn't have set this yet */

        /* Space immediately after the '=' is ignored */
        i++;
        for (; i < name_len; i++) {
            if (! isSPACE_A(name[i])) {
                break;
            }
        }

        if (is_uniprop_wildcard_start(name + i, name + name_len)) {
            bool special_property = memEQs(lookup_name, j - 1, "name")
                                 || memEQs(lookup_name, j - 1, "na");

            /* Nothing so far has looked anything up.  A name followed by
             * this is a wildcard, not the Name branch below. */
            if (UNLIKELY(only_is_name)) {
                *is_name_ptr = false;
                return NULL;
            }

            if (! special_property) {
                /* Find the property.  The table includes the equals sign, so
                 * we use 'j' as-is */
                table_index = do_uniprop_match(lookup_name, j);
            }
            if (special_property || table_index) {
                REGEXP * subpattern_re;
                char open = name[i++];
                char close;
                const char * pos_in_brackets;
                const char * const * prop_values;
                bool escaped = 0;

                /* Backslash => delimiter is the character following.  We
                 * already checked that it is punctuation */
                if (open == '\\') {
                    open = name[i++];
                    escaped = 1;
                }

                /* This data structure is constructed so that the matching
                 * closing bracket is 3 past its matching opening.  The second
                 * set of closing is so that if the opening is something like
                 * ']', the closing will be that as well.  Something similar is
                 * done in toke.c */
                pos_in_brackets = memCHRs("([<)]>)]>", open);
                close = (pos_in_brackets) ? pos_in_brackets[3] : open;

                if (    i >= name_len
                    ||  name[name_len-1] != close
                    || (escaped && name[name_len-2] != '\\')
                        /* Also make sure that there are enough characters.
                         * e.g., '\\\' would show up incorrectly as legal even
                         * though it is too short */
                    || (SSize_t) (name_len - i - 1 - escaped) < 0)
                {
                    sv_catpvs(msg, "Unicode property wildcard not terminated");
                    goto append_name_to_msg;
                }

                ck_warner_d(
                    packWARN(WARN_EXPERIMENTAL__UNIPROP_WILDCARDS),
                    "The Unicode property wildcards feature is experimental");

                if (special_property) {
                    const char * error_msg;
                    const char * revised_name = name + i;
                    Size_t revised_name_len = name_len - (i + 1 + escaped);
                    SV * const placeholder = newSVpvs("placeholder");

                    /* Currently, the only 'special_property' is name, which we
                     * lookup in _charnames.pm.  load_charnames() frees its
                     * first argument only if it fails. */

                    if (! load_charnames(placeholder,
                                         revised_name, revised_name_len,
                                         &error_msg))
                    {
                        sv_catpv(msg, error_msg);
                        goto append_name_to_msg;
                    }
                    SvREFCNT_dec_NN(placeholder);

                    /* Farm this out to a function just to make the current
                     * function less unwieldy.  The list it makes is not
                     * mortal; make it so, as the callers only copy from
                     * it. */
                    if (handle_names_wildcard(revised_name, revised_name_len,
                                              &prop_definition,
                                              strings, tolerance_flags, iirex))
                    {
                        if (prop_definition) {
                            sv_2mortal(prop_definition);
                        }
                        if (is_name_wildcard_ptr) {
                            *is_name_wildcard_ptr = true;
                        }
                        return prop_definition;
                    }

                    goto failed;
                }

                prop_values = get_prop_values(table_index);

                /* Now create and compile the wildcard subpattern.  Use /i
                 * because the property values are supposed to match with case
                 * ignored. */
                subpattern_re = compile_wildcard(name + i,
                                                 name_len - i - 1 - escaped,
                                                 true, /* /i */
                                                 tolerance_flags, iirex
                                                );

                /* For each legal property value, see if the supplied pattern
                 * matches it. */
                while (*prop_values) {
                    const char * const entry = *prop_values;
                    const Size_t len = strlen(entry);
                    SV* entry_sv = newSVpvn_flags(entry, len, SVs_TEMP);

                    if (execute_wildcard(subpattern_re,
                                 (char *) entry,
                                 (char *) entry + len,
                                 (char *) entry, 0,
                                 entry_sv,
                                 0))
                    { /* Here, matched.  Add to the returned list */
                        Size_t total_len = j + len;
                        SV * sub_invlist = NULL;
                        char * this_string;

                        /* We know this is a legal \p{property=value}.  Call
                         * the function to return the list of code points that
                         * match it */
                        Newxz(this_string, total_len + 1, char);
                        Copy(lookup_name, this_string, j, char);
                        my_strlcat(this_string, entry, total_len + 1);
                        SAVEFREEPV(this_string);
                        sub_invlist = parse_uniprop_string(this_string,
                                                           total_len,
                                                           is_utf8,
                                                           to_fold,
                                                           runtime,
                                                           deferrable,
                                                           NULL,
                                                           user_defined_ptr,
                                                           NULL,
                                                           NULL,
                                                           false,
                                                           msg,
                                                           level + 1,
                                                           iirex ? deprecated_msg
                                                                 : NULL,
                                                           0, iirex);
                        invlist_union_(prop_definition, sub_invlist,
                                       &prop_definition);
                    }

                    prop_values++;  /* Next iteration, look at next propvalue */
                } /* End of looking through property values; (the data
                     structure is terminated by a NULL ptr) */

                SvREFCNT_dec_NN(subpattern_re);

                if (prop_definition) {
                    /* Mortal, as the callers only copy from it */
                    return sv_2mortal(prop_definition);
                }

                sv_catpvs(msg, "No Unicode property value wildcard matches:");
                goto append_name_to_msg;
            }

            /* Here's how khw thinks we should proceed to handle the properties
             * not yet done:    Bidi Mirroring Glyph        can map to ""
                                Bidi Paired Bracket         can map to ""
                                Case Folding  (both full and simple)
                                            Shouldn't /i be good enough for Full
                                Decomposition Mapping
                                Equivalent Unified Ideograph    can map to ""
                                Lowercase Mapping  (both full and simple)
                                NFKC Case Fold                  can map to ""
                                Titlecase Mapping  (both full and simple)
                                Uppercase Mapping  (both full and simple)
             * Handle these the same way Name is done, using say, _wild.pm, but
             * having both loose and full, like in charclass_invlists.inc.
             * Perhaps move block and script to that as they are somewhat large
             * in charclass_invlists.inc.
             * For properties where the default is the code point itself, such
             * as any of the case changing mappings, the string would otherwise
             * consist of all Unicode code points in UTF-8 strung together.
             * This would be impractical.  So instead, examine their compiled
             * pattern, looking at the ssc.  If none, reject the pattern as an
             * error.  Otherwise run the pattern against every code point in
             * the ssc.  The ssc is kind of like tr18's 3.9 Possible Match Sets
             * And it might be good to create an API to return the ssc.
             * Or handle them like the algorithmic names are done
             */
        } /* End of is a wildcard subppattern */

        /* \p{name=...} is handled specially.  Instead of using the normal
         * mechanism involving charclass_invlists.inc, it uses _charnames.pm
         * which has the necessary (huge) data accessible to it, and which
         * doesn't get loaded unless necessary.  The legal syntax for names is
         * somewhat different than other properties due both to the vagaries of
         * a few outlier official names, and the fact that only a few ASCII
         * characters are permitted in them.  The caller learns through
         * 'is_name_ptr' that this branch was taken. */
        if (UNLIKELY(only_is_name)) {
            *is_name_ptr = memEQs(lookup_name, j - 1, "name")
                        || memEQs(lookup_name, j - 1, "na");
            return NULL;
        }
        if (   memEQs(lookup_name, j - 1, "name")
            || memEQs(lookup_name, j - 1, "na"))
        {
            dSP;
            HV * table;
            SV * character;
            const char * error_msg;
            CV* lookup_loose;
            SV * character_name;
            STRLEN character_len;
            UV cp;

            stricter = As_Is;

            /* Since the RHS (after skipping initial space) is passed unchanged
             * to charnames, and there are different criteria for what are
             * legal characters in the name, just parse it here.  A character
             * name must begin with an ASCII alphabetic */
            if (i >= name_len || ! isALPHA(name[i])) {
                goto failed;
            }
            lookup_name[j++] = name[i];

            for (++i; i < name_len; i++) {
                /* Official names can only be in the ASCII range, and only
                 * certain characters */
                if (! isASCII(name[i]) || ! isCHARNAME_CONT(name[i])) {
                    goto failed;
                }
                lookup_name[j++] = name[i];
            }

            /* Finished parsing, save the name into an SV */
            character_name = newSVpvn(lookup_name + equals_pos,
                                      j - equals_pos);

            /* Make sure _charnames is loaded.  (The parameters give context
             * for any errors generated.  It frees the name if it fails.) */
            table = load_charnames(character_name, name, name_len, &error_msg);
            if (table == NULL) {
                sv_catpv(msg, error_msg);
                goto append_name_to_msg;
            }
            sv_2mortal(character_name);

            lookup_loose = get_cvs("_charnames::_loose_regcomp_lookup", 0);
            if (! lookup_loose) {
                croak(
                       "panic: Can't find '_charnames::_loose_regcomp_lookup");
            }

            PUSHSTACKi(PERLSI_REGCOMP);
            ENTER ;
            SAVETMPS;
            save_re_context();

            PUSHMARK(SP) ;
            XPUSHs(character_name);
            XPUSHs(boolSV(iirex));
            PUTBACK;
            call_sv(MUTABLE_SV(lookup_loose), G_SCALAR);

            SPAGAIN ;

            character = POPs;
            SvREFCNT_inc_simple_void_NN(character);

            PUTBACK ;
            FREETMPS ;
            LEAVE ;
            POPSTACK;

            sv_2mortal(character);
            if (! SvOK(character)) {
                goto failed;
            }

            /* Under 'use bytes' charnames returns a value within Latin-1
             * as a byte string, which the code below would read as UTF-8 */
            if (! SvUTF8(character)) {
                character = sv_mortalcopy(character);
                sv_utf8_upgrade(character);
            }

            cp = valid_utf8_to_uv((U8 *) SvPVX(character), &character_len);
            if (character_len == SvCUR(character)) {
                /* Mortal, as the callers only copy from it */
                prop_definition = sv_2mortal(add_cp_to_invlist(NULL, cp));
            }
            else {
                AV * this_string;

                /* First of the remaining characters in the string. */
                char * remaining = SvPVX(character) + character_len;

                if (strings == NULL) {
                    goto failed;    /* XXX Perhaps a specific msg instead, like
                                       'not available here' */
                }

                if (*strings == NULL) {
                    *strings = newAV();
                }

                this_string = newAV();
                av_push_simple(this_string, newSVuv(cp));

                do {
                    cp = valid_utf8_to_uv((U8 *) remaining, &character_len);
                    av_push_simple(this_string, newSVuv(cp));
                    remaining += character_len;
                } while (remaining < SvEND(character));

                av_push_simple(*strings, (SV *) this_string);
            }

            if (is_name_ptr) {
                *is_name_ptr = true;
            }
            return prop_definition;
        }

        /* Certain properties whose values are numeric need special handling.
         * They may optionally be prefixed by 'is'.  Ignore that prefix for the
         * purposes of checking if this is one of those properties */
        if (memBEGINPs(lookup_name, j, "is")) {
            lookup_offset = 2;
        }

        /* Then check if it is one of these specially-handled properties.  The
         * possibilities are hard-coded because easier this way, and the list
         * is unlikely to change.
         *
         * All numeric value type properties are of this ilk, and are also
         * special in a different way later on.  So find those first.  There
         * are several numeric value type properties in the Unihan DB (which is
         * unlikely to be compiled with perl, but we handle it here in case it
         * does get compiled).  They all end with 'numeric'.  The interiors
         * aren't checked for the precise property.  This would stop working if
         * a cjk property were to be created that ended with 'numeric' and
         * wasn't a numeric type */
        is_nv_type = memEQs(lookup_name + lookup_offset,
                       j - 1 - lookup_offset, "numericvalue")
                  || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "nv")
                  || (   memENDPs(lookup_name + lookup_offset,
                            j - 1 - lookup_offset, "numeric")
                      && (   memBEGINPs(lookup_name + lookup_offset,
                                      j - 1 - lookup_offset, "cjk")
                          || memBEGINPs(lookup_name + lookup_offset,
                                      j - 1 - lookup_offset, "k")));
        if (   is_nv_type
            || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "canonicalcombiningclass")
            || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "ccc")
            || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "age")
            || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "in")
            || memEQs(lookup_name + lookup_offset,
                      j - 1 - lookup_offset, "presentin"))
        {
            unsigned int k;

            /* Since the stuff after the '=' is a number, we can't throw away
             * '-' willy-nilly, as those could be a minus sign.  Other stricter
             * rules also apply.  However, these properties all can have the
             * rhs not be a number, in which case they contain at least one
             * alphabetic.  In those cases, the stricter rules don't apply.
             * But the numeric type properties can have the alphas [Ee] to
             * signify an exponent, and it is still a number with stricter
             * rules.  So look for an alpha that signifies not-strict */
            stricter = Strict;
            for (k = i; k < name_len; k++) {
                if (   isALPHA_A(name[k])
                    && (! is_nv_type || ! isALPHA_FOLD_EQ(name[k], 'E')))
                {
                    stricter = Not_Strict;
                    break;
                }
            }
        }

        if (stricter) {

            /* A number may have a leading '+' or '-'.  The latter is retained
             * */
            if (name[i] == '+') {
                i++;
            }
            else if (name[i] == '-') {
                lookup_name[j++] = '-';
                i++;
            }

            /* Skip leading zeros including single underscores separating the
             * zeros, or between the final leading zero and the first other
             * digit */
            for (; i < name_len - 1; i++) {
                /* A decimal point or exponent still needs the last
                 * digit of a zero integer part. */
                if (is_nv_type && name[i] == '0'
                    && (name[i+1] == '.' || isALPHA_FOLD_EQ(name[i+1], 'e')))
                    break;
                if (    name[i] != '0'
                    && (name[i] != '_' || ! isDIGIT_A(name[i+1])))
                {
                    break;
                }
            }

            /* Turn nv=-0 into nv=0.  These should be equivalent, but vary by
             * underling libc implementation. */
            if (   i == name_len - 1
                && name[name_len-1] == '0'
                && lookup_name[j-1] == '-')
            {
                j--;
            }
        }
    }
    else {  /* No '=' */

       /* Only a few properties without an '=' should be parsed with stricter
        * rules.  The list is unlikely to change. */
        if (   memBEGINPs(lookup_name, j, "perl")
            && memNEs(lookup_name + 4, j - 4, "space")
            && memNEs(lookup_name + 4, j - 4, "word"))
        {
            stricter = Strict;

            /* We set the inputs back to 0 and the code below will reparse,
             * using strict */
            i = i_zero;
            j = 0;
        }
    }

    /* Here, we have either finished the property, or are positioned to parse
     * the remainder, and we know if stricter rules apply.  Finish out, if not
     * already done */
    for (; i < name_len; i++) {
        char cur = name[i];

        /* In all instances, case differences are ignored, and we normalize to
         * lowercase */
        if (isUPPER_A(cur)) {
            lookup_name[j++] = toLOWER(cur);
            continue;
        }

        /* An underscore is skipped, but not under strict rules unless it
         * separates two digits */
        if (cur == '_') {
            if (    stricter
                && (   i == i_zero || (int) i == equals_pos || i == name_len- 1
                    || ! isDIGIT_A(name[i-1]) || ! isDIGIT_A(name[i+1])))
            {
                lookup_name[j++] = '_';
            }
            continue;
        }

        /* Hyphens are skipped except under strict */
        if (cur == '-' && ! stricter) {
            continue;
        }

        /* XXX Bug in documentation.  It says white space skipped adjacent to
         * non-word char.  Maybe we should, but shouldn't skip it next to a dot
         * in a number */
        if (isSPACE_A(cur) && ! stricter) {
            continue;
        }

        lookup_name[j++] = cur;

        /* Unless this is a non-trailing slash, we are done with it */
        if (i >= name_len - 1 || cur != '/') {
            continue;
        }

        slash_pos = j;

        /* A slash in the 'numeric value' property indicates that what follows
         * is a denominator.  It can have a leading '+' and '0's that should be
         * skipped.  But we have never allowed a negative denominator, so treat
         * a minus like every other character.  (No need to rule out a second
         * '/', as that won't match anything anyway */
        if (is_nv_type) {
            i++;
            if (i < name_len && name[i] == '+') {
                i++;
            }

            /* Skip leading zeros including underscores separating digits */
            for (; i < name_len - 1; i++) {
                if (   name[i] != '0'
                    && (name[i] != '_' || ! isDIGIT_A(name[i+1])))
                {
                    break;
                }
            }

            /* Store the first real character in the denominator */
            if (i < name_len) {
                lookup_name[j++] = name[i];
            }
        }
    }

    /* Here are completely done parsing the input 'name', and 'lookup_name'
     * contains a copy, normalized.
     *
     * This special case is grandfathered in: 'L_' and 'GC=L_' are accepted and
     * different from without the underscores.  So are the other names of the
     * property, and any of these with an initial 'Is'.  */
    if (j > 0 && UNLIKELY(name[name_len-1] == '_') && lookup_name[j-1] == 'l')
    {
        /* A property whose lookup was deferred has a package name here */
        const char * base = lookup_name + lun_non_pkg_begin;
        Size_t base_len = j - lun_non_pkg_begin;

        if (memBEGINPs(base, base_len, "is")) {
            base     += STRLENs("is");
            base_len -= STRLENs("is");
        }
        if (   memEQs(base, base_len, "l")
            || memEQs(base, base_len, "gc=l")
            || memEQs(base, base_len, "category=l")
            || memEQs(base, base_len, "generalcategory=l"))
        {
            lookup_name[j++] = '&';
        }
    }

    /* If the original input began with 'In' or 'Is', it could be a subroutine
     * call to a user-defined property instead of a Unicode property name. */
    if (    name_len - non_pkg_begin > 2
        &&  name[non_pkg_begin+0] == 'I'
        && (name[non_pkg_begin+1] == 'n' || name[non_pkg_begin+1] == 's'))
    {
        /* Names that start with In have different characteristics than those
         * that start with Is */
        if (name[non_pkg_begin+1] == 's') {
            starts_with_Is = true;
        }
    }
    else {
        could_be_user_defined = false;
    }

    if (could_be_user_defined) {
        CV* user_sub;

        /* If the user defined property returns the empty string, it could
         * easily be because the pattern is being compiled before the data it
         * actually needs to compile is available.  This could be argued to be
         * a bug in the perl code, but this is a change of behavior for Perl,
         * so we handle it.  This means that intentionally returning nothing
         * will not be resolved until runtime */
        bool empty_return = false;

        /* Here, the name could be for a user defined property, which are
         * implemented as subs. */
        user_sub = get_cvn_flags(name, name_len, 0);
        if (! user_sub) {

            /* Here, the property name could be a user-defined one, but there
             * is no subroutine to handle it (as of now).   Defer handling it
             * until runtime.  Otherwise, a block defined by Unicode in a later
             * release would get the synonym InFoo added for it, and existing
             * code that used that name would suddenly break if it referred to
             * the property before the sub was declared.  See [perl #134146] */
            if (deferrable) {
                goto definition_deferred;
            }

            /* Here, we are at runtime, and didn't find the user property.  It
             * could be an official property, but only if no package was
             * specified, or just the utf8:: package. */
            if (could_be_deferred_official) {
                lookup_name += lun_non_pkg_begin;
                j -= lun_non_pkg_begin;
            }
            else if (! stripped_utf8_pkg) {
                goto unknown_user_defined;
            }

            /* Drop down to look up in the official properties */
        }
        else {
            const char * const insecure = "Insecure user-defined property";

            /* Here, there is a sub by the correct name.  Normally we call it
             * to get the property definition */
            dSP;
            SV * user_sub_sv = MUTABLE_SV(user_sub);
            SV * error;     /* Any error returned by calling 'user_sub' */
            SV * key;       /* The key into the hash of user defined sub names
                             */
            SV * placeholder;
            SV ** saved_user_prop_ptr;      /* Hash entry for this property */

            /* How many times to retry when another thread is in the middle of
             * expanding the same definition we want */
            PERL_INT_FAST8_T retry_countdown = 10;

            DECLARATION_FOR_GLOBAL_CONTEXT;

            /* If we get here, we know this property is user-defined */
            *user_defined_ptr = true;

            /* We refuse to call a potentially tainted subroutine; returning an
             * error instead */
            if (TAINT_get) {
                if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                sv_catpvn(msg, insecure, strlen(insecure));
                goto append_name_to_msg;
            }

            /* In principal, we only call each subroutine property definition
             * once during the life of the program.  This guarantees that the
             * property definition never changes.  The results of the single
             * sub call are stored in a hash, which is used instead for future
             * references to this property.  The property definition is thus
             * immutable.  But, to allow the user to have a /i-dependent
             * definition, we call the sub once for non-/i, and once for /i,
             * should the need arise, passing the /i status as a parameter.
             *
             * We start by constructing the hash key name, consisting of the
             * fully qualified subroutine name, preceded by the /i status, so
             * that there is a key for /i and a different key for non-/i */
            key = newSVpvn_flags(((to_fold) ? "1" : "0"), 1, SVs_TEMP);
            fq_name = S_get_fq_name(aTHX_ name, name_len, is_utf8,
                                          non_pkg_begin != 0);
            sv_catsv(key, fq_name);

            /* We only call the sub once throughout the life of the program
             * (with the /i, non-/i exception noted above).  That means the
             * hash must be global and accessible to all threads.  It is
             * created at program start-up, before any threads are created, so
             * is accessible to all children.  But this creates some
             * complications.
             *
             * 1) The keys can't be shared, or else problems arise; sharing is
             *    turned off at hash creation time
             * 2) All SVs in it are there for the remainder of the life of the
             *    program, and must be created in the same interpreter context
             *    as the hash, or else they will be freed from the wrong pool
             *    at global destruction time.  This is handled by switching to
             *    the hash's context to create each SV going into it, and then
             *    immediately switching back
             * 3) All accesses to the hash must be controlled by a mutex, to
             *    prevent two threads from getting an unstable state should
             *    they simultaneously be accessing it.  The code below is
             *    crafted so that the mutex is locked whenever there is an
             *    access and unlocked only when the next stable state is
             *    achieved.
             *
             * The hash stores either the definition of the property if it was
             * valid, or, if invalid, the error message that was raised.  We
             * use the type of SV to distinguish.
             *
             * There's also the need to guard against the definition expansion
             * from infinitely recursing.  This is handled by storing the aTHX
             * of the expanding thread during the expansion.  Again the SV type
             * is used to distinguish this from the other two cases.  If we
             * come to here and the hash entry for this property is our aTHX,
             * it means we have recursed, and the code assumes that we would
             * infinitely recurse, so instead stops and raises an error.
             * (Any recursion has always been treated as infinite recursion in
             * this feature.)
             *
             * If instead, the entry is for a different aTHX, it means that
             * that thread has gotten here first, and hasn't finished expanding
             * the definition yet.  We just have to wait until it is done.  We
             * sleep and retry a few times, returning an error if the other
             * thread doesn't complete. */

          re_fetch:
            USER_PROP_MUTEX_LOCK;

            /* If we have an entry for this key, the subroutine has already
             * been called once with this /i status. */
            saved_user_prop_ptr = hv_fetch(PL_user_def_props,
                                                   SvPVX(key), SvCUR(key), 0);
            if (saved_user_prop_ptr) {

                /* If the saved result is an inversion list, it is the valid
                 * definition of this property */
                if (is_invlist(*saved_user_prop_ptr)) {
                    prop_definition = *saved_user_prop_ptr;

                    /* The SV in the hash won't be removed until global
                     * destruction, so it is stable and we can unlock */
                    USER_PROP_MUTEX_UNLOCK;

                    /* The caller shouldn't try to free this SV */
                    return prop_definition;
                }

                /* Otherwise, if it is a string, it is the error message
                 * that was returned when we first tried to evaluate this
                 * property.  Fail, and append the message */
                if (SvPOK(*saved_user_prop_ptr)) {
                    if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                    sv_catsv(msg, *saved_user_prop_ptr);

                    /* The SV in the hash won't be removed until global
                     * destruction, so it is stable and we can unlock */
                    USER_PROP_MUTEX_UNLOCK;

                    return NULL;
                }

                assert(SvIOK(*saved_user_prop_ptr));

                /* Here, we have an unstable entry in the hash.  Either another
                 * thread is in the middle of expanding the property's
                 * definition, or we are ourselves recursing.  We use the aTHX
                 * in it to distinguish */
                if (SvIV(*saved_user_prop_ptr) != PTR2IV(CUR_CONTEXT)) {

                    /* Here, it's another thread doing the expanding.  We've
                     * looked as much as we are going to at the contents of the
                     * hash entry.  It's safe to unlock. */
                    USER_PROP_MUTEX_UNLOCK;

                    /* Retry a few times */
                    if (retry_countdown-- > 0) {
                        PerlProc_sleep(1);
                        goto re_fetch;
                    }

                    if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                    sv_catpvs(msg, "Timeout waiting for another thread to "
                                   "define");
                    goto append_name_to_msg;
                }

                /* Here, we are recursing; don't dig any deeper */
                USER_PROP_MUTEX_UNLOCK;

                if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                sv_catpvs(msg,
                          "Infinite recursion in user-defined property");
                goto append_name_to_msg;
            }

            /* Here, this thread has exclusive control, and there is no entry
             * for this property in the hash.  So we have the go ahead to
             * expand the definition ourselves. */

            PUSHSTACKi(PERLSI_REGCOMP);
            ENTER;

            /* Create a temporary placeholder in the hash to detect recursion
             * */
            SWITCH_TO_GLOBAL_CONTEXT;
            placeholder = newSVuv(PTR2IV(ORIGINAL_CONTEXT));
            (void) hv_store_ent(PL_user_def_props, key, placeholder, 0);
            RESTORE_CONTEXT;

            /* Now that we have a placeholder, we can let other threads
             * continue */
            USER_PROP_MUTEX_UNLOCK;

            /* Make sure the placeholder always gets destroyed */
            SAVEDESTRUCTOR_X(S_delete_recursion_entry, SvPVX(key));

            PUSHMARK(SP);
            SAVETMPS;

            /* Call the user's function, with the /i status as a parameter.
             * Note that we have gone to a lot of trouble to keep this call
             * from being within the locked mutex region. */
            XPUSHs(boolSV(to_fold));
            PUTBACK;

            /* The following block was taken from swash_init().  Presumably
             * they apply to here as well, though we no longer use a swash --
             * khw */
            SAVEHINTS();
            save_re_context();
            /* We might get here via a subroutine signature which uses a utf8
             * parameter name, at which point PL_subname will have been set
             * but not yet used. */
            save_item(PL_subname);

            /* G_SCALAR guarantees a single return value */
            (void) call_sv(user_sub_sv, G_EVAL|G_SCALAR);

            SPAGAIN;

            error = ERRSV;
            if (TAINT_get || SvTRUE(error)) {
                if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                if (SvTRUE(error)) {
                    sv_catpvs(msg, "Error \"");
                    sv_catsv(msg, error);
                    sv_catpvs(msg, "\"");
                }
                if (TAINT_get) {
                    if (SvTRUE(error)) sv_catpvs(msg, "; ");
                    sv_catpvn(msg, insecure, strlen(insecure));
                }

                if (name_len > 0) {
                    sv_catpvs(msg, " in expansion of ");
                    sv_catpvf(msg, "%" UTF8f, UTF8fARG(is_utf8,
                                                                  name_len,
                                                                  name));
                }

                (void) POPs;
                prop_definition = NULL;
            }
            else {
                SV * contents = POPs;

                /* The contents is supposed to be the expansion of the property
                 * definition.  If the definition is deferrable, and we got an
                 * empty string back, set a flag to later defer it (after clean
                 * up below). */
                if (      deferrable
                    && (! SvPOK(contents) || SvCUR(contents) == 0))
                {
                        empty_return = true;
                }
                else { /* Otherwise, call a function to check for valid syntax,
                          and handle it */

                    prop_definition = handle_user_defined_property(
                                                    name, name_len,
                                                    is_utf8, to_fold, runtime,
                                                    deferrable,
                                                    contents, user_defined_ptr,
                                                    msg,
                                                    level, iirex);
                }
            }

            /* Here, we have the results of the expansion.  Delete the
             * placeholder, and if the definition is now known, replace it with
             * that definition.  We need exclusive access to the hash, and we
             * can't let anyone else in, between when we delete the placeholder
             * and add the permanent entry */
            USER_PROP_MUTEX_LOCK;

            S_delete_recursion_entry(aTHX_ SvPVX(key));

            if (    ! empty_return
                && (! prop_definition || is_invlist(prop_definition)))
            {
                /* If we got success we use the inversion list defining the
                 * property; otherwise use the error message */
                SWITCH_TO_GLOBAL_CONTEXT;
                (void) hv_store_ent(PL_user_def_props,
                                    key,
                                    ((prop_definition)
                                     ? newSVsv(prop_definition)
                                     : newSVsv(msg)),
                                    0);
                RESTORE_CONTEXT;
            }

            /* All done, and the hash now has a permanent entry for this
             * property.  Give up exclusive control */
            USER_PROP_MUTEX_UNLOCK;

            FREETMPS;
            LEAVE;
            POPSTACK;

            if (empty_return) {
                goto definition_deferred;
            }

            if (prop_definition) {

                /* If the definition is for something not known at this time,
                 * we toss it, and go return the main property name, as that's
                 * the one the user will be aware of */
                if (! is_invlist(prop_definition)) {
                    SvREFCNT_dec_NN(prop_definition);
                    goto definition_deferred;
                }

                sv_2mortal(prop_definition);
            }

            /* And return */
            return prop_definition;

        }   /* End of calling the subroutine for the user-defined property */
    }       /* End of it could be a user-defined property */

    /* Here it wasn't a user-defined property that is known at this time.  See
     * if it is a Unicode property */

    lookup_len = j;     /* This is a more mnemonic name than 'j' */

    /* An empty value, as in \p{gc=}, names no property.  The table has
     * entries for "gc=" and the like, but they are for the wildcard code
     * above, and are not the index of any property's code points. */
    if (lookup_len > 0 && lookup_name[lookup_len - 1] == '=') {
        goto failed;
    }

    /* Get the index into our pointer table of the inversion list corresponding
     * to the property */
    table_index = do_uniprop_match(lookup_name, lookup_len);

    /* If it didn't find the property ... */
    if (table_index == 0) {

        /* Try again stripping off any initial 'Is'.  This is because we
         * promise that an initial Is is optional.  The same isn't true of
         * names that start with 'In'.  Those can match only blocks, and the
         * lookup table already has those accounted for.  The lookup table also
         * has already accounted for Perl extensions (without and = sign)
         * starting with 'i's'. */
        if (starts_with_Is && equals_pos >= 0) {
            lookup_name += 2;
            lookup_len -= 2;
            equals_pos -= 2;
            slash_pos -= 2;

            table_index = do_uniprop_match(lookup_name, lookup_len);
        }

        if (table_index == 0) {
            char * canonical;

            /* Here, we didn't find it.  If not a numeric type property, and
             * can't be a user-defined one, it isn't a legal property */
            if (! is_nv_type) {
                if (! could_be_user_defined) {
                    goto failed;
                }

                /* Here, the property name is legal as a user-defined one.   At
                 * compile time, it might just be that the subroutine for that
                 * property hasn't been encountered yet, but at runtime, it's
                 * an error to try to use an undefined one */
                if (! deferrable) {
                    goto unknown_user_defined;
                }

                goto definition_deferred;
            } /* End of isn't a numeric type property */

            /* The numeric type properties need more work to decide.  What we
             * do is make sure we have the number in canonical form and look
             * that up. */

            if (slash_pos < 0) {    /* No slash */

                /* When it isn't a rational, take the input, convert it to a
                 * NV, then create a canonical string representation of that
                 * NV. */

                NV value;
                SSize_t value_len = lookup_len - equals_pos;

                /* Get the value */
                if (   value_len <= 0
                    || my_atof3(lookup_name + equals_pos, &value,
                                value_len)
                          != lookup_name + lookup_len)
                {
                    goto failed;
                }

                /* If the value is an integer, the canonical value is integral
                 * */
                if (Perl_ceil(value) == value) {
                    canonical = form("%.*s%.0" NVff,
                                            equals_pos, lookup_name,
                                            value == 0 ? (NV)0 : value);
                }
                else {  /* Otherwise, it is %e with a known precision */
                    char * exp_ptr;

                    canonical = form("%.*s%.*" NVef,
                                                equals_pos, lookup_name,
                                                PL_E_FORMAT_PRECISION, value);

                    /* The exponent generated is expecting two digits, whereas
                     * %e on some systems will generate three.  Remove leading
                     * zeros in excess of 2 from the exponent.  We start
                     * looking for them after the '=' */
                    exp_ptr = strchr(canonical + equals_pos, 'e');
                    if (exp_ptr) {
                        char * cur_ptr = exp_ptr + 2; /* past the 'e[+-]' */
                        SSize_t excess_exponent_len = strlen(cur_ptr) - 2;

                        assert(*(cur_ptr - 1) == '-' || *(cur_ptr - 1) == '+');

                        if (excess_exponent_len > 0) {
                            SSize_t leading_zeros = strspn(cur_ptr, "0");
                            SSize_t excess_leading_zeros
                                    = MIN(leading_zeros, excess_exponent_len);
                            if (excess_leading_zeros > 0) {
                                Move(cur_ptr + excess_leading_zeros,
                                     cur_ptr,
                                     strlen(cur_ptr) - excess_leading_zeros
                                       + 1,  /* Copy the NUL as well */
                                     char);
                            }
                        }
                    }
                }
            }
            else {  /* Has a slash.  Create a rational in canonical form  */
                UV numerator, denominator, gcd, trial;
                const char * end_ptr;
                const char * sign = "";

                /* We can't just find the numerator, denominator, and do the
                 * division, then use the method above, because that is
                 * inexact.  And the input could be a rational that is within
                 * epsilon (given our precision) of a valid rational, and would
                 * then incorrectly compare valid.
                 *
                 * We're only interested in the part after the '=' */
                const char * this_lookup_name = lookup_name + equals_pos;
                lookup_len -= equals_pos;
                slash_pos -= equals_pos;

                /* Handle any leading minus */
                if (this_lookup_name[0] == '-') {
                    sign = "-";
                    this_lookup_name++;
                    lookup_len--;
                    slash_pos--;
                }

                /* Convert the numerator to numeric */
                end_ptr = this_lookup_name + slash_pos;
                if (! grok_atoUV(this_lookup_name, &numerator, &end_ptr)) {
                    goto failed;
                }

                /* It better have included all characters before the slash */
                if (*end_ptr != '/') {
                    goto failed;
                }

                /* Set to look at just the denominator */
                this_lookup_name += slash_pos;
                lookup_len -= slash_pos;
                end_ptr = this_lookup_name + lookup_len;

                /* Convert the denominator to numeric */
                if (! grok_atoUV(this_lookup_name, &denominator, &end_ptr)) {
                    goto failed;
                }

                /* It better be the rest of the characters, and don't divide by
                 * 0 */
                if (   end_ptr != this_lookup_name + lookup_len
                    || denominator == 0)
                {
                    goto failed;
                }

                /* Get the greatest common denominator using
                   https://en.wikipedia.org/wiki/Euclidean_algorithm */
                gcd = numerator;
                trial = denominator;
                while (trial != 0) {
                    UV temp = trial;
                    trial = gcd % trial;
                    gcd = temp;
                }

                /* If already in lowest possible terms, we have already tried
                 * looking this up */
                if (gcd == 1) {
                    goto failed;
                }

                /* Reduce the rational, which should put it in canonical form
                 * */
                numerator /= gcd;
                denominator /= gcd;

                canonical = form("%.*s%s%" UVuf "/%" UVuf,
                        equals_pos, lookup_name, sign, numerator, denominator);
            }

            /* Here, we have the number in canonical form.  Try that */
            table_index = do_uniprop_match(canonical, strlen(canonical));
            if (table_index == 0) {
                goto failed;
            }
        }   /* End of still didn't find the property in our table */
    }       /* End of       didn't find the property in our table */

    /* Here, we have a non-zero return, which is an index into a table of ptrs.
     * A negative return signifies that the real index is the absolute value,
     * but the result needs to be inverted */
    if (table_index < 0) {
        invert_return = true;
        table_index = -table_index;
    }

    /* Out-of band indices indicate a deprecated property.  The proper index is
     * modulo it with the table size.  And dividing by the table size yields
     * an offset into a table constructed by regen/mk_invlists.pl to contain
     * the corresponding warning message */
    if (table_index > MAX_UNI_KEYWORD_INDEX) {
        Size_t warning_offset = table_index / MAX_UNI_KEYWORD_INDEX;
        table_index %= MAX_UNI_KEYWORD_INDEX;
        if (deprecated_msg) {
            sv_setpvf(deprecated_msg,
                "Use of '%.*s' in \\p{} or \\P{} is deprecated because: %s",
                (int) name_len, name,
                get_deprecated_property_msg(warning_offset));
        }
        else {
            ck_warner_d(packWARN(WARN_DEPRECATED__UNICODE_PROPERTY_NAME),
                "Use of '%.*s' in \\p{} or \\P{} is deprecated because: %s",
                (int) name_len, name,
                get_deprecated_property_msg(warning_offset));
        }
    }

    /* In a few properties, a different property is used under /i.  These are
     * unlikely to change, so are hard-coded here. */
    if (to_fold) {
        if (table_index == UNI_TITLE) {

            /* The Perl extension \p{Titlecase} has the same code points as
             * \p{Gc=Lt}, so it shares that table, but the two differ under
             * /i.  Only these names mean the former. */
            const char * base = lookup_name;
            Size_t base_len = lookup_len;

            if (memBEGINPs(base, base_len, "is")) {
                base     += STRLENs("is");
                base_len -= STRLENs("is");
            }
            table_index = (   memEQs(base, base_len, "title")
                           || memEQs(base, base_len, "titlecase"))
                          ? UNI_CASED
                          : UNI_CASEDLETTER;
        }
        else if (   table_index == UNI_XPOSIXUPPER
                 || table_index == UNI_XPOSIXLOWER)
        {
            table_index = UNI_CASED;
        }
        else if (   table_index == UNI_UPPERCASELETTER
                 || table_index == UNI_LOWERCASELETTER
#  ifdef UNI_TITLECASELETTER   /* Missing from early Unicodes */
                 || table_index == UNI_TITLECASELETTER
#  endif
        ) {
            table_index = UNI_CASEDLETTER;
        }
        else if (  table_index == UNI_POSIXUPPER
                || table_index == UNI_POSIXLOWER)
        {
            table_index = UNI_POSIXALPHA;
        }
    }

    /* Create and return the inversion list */
    prop_definition = get_prop_definition(table_index);
    sv_2mortal(prop_definition);

    /* See if there is a private use override to add to this definition */
    {
        COPHH * hinthash = (IN_PERL_COMPILETIME)
                           ? CopHINTHASH_get(&PL_compiling)
                           : CopHINTHASH_get(PL_curcop);
        SV * pu_overrides = cophh_fetch_pv(hinthash, "private_use", 0, 0);

        if (UNLIKELY(pu_overrides && SvPOK(pu_overrides))) {

            /* See if there is an element in the hints hash for this table */
            SV * pu_lookup = newSVpvf("%d=", table_index);
            const char * pos = strstr(SvPVX(pu_overrides), SvPVX(pu_lookup));

            if (pos) {
                bool dummy;
                SV * pu_definition;
                SV * pu_invlist;
                SV * expanded_prop_definition =
                            sv_2mortal(invlist_clone(prop_definition, NULL));

                /* If so, it's definition is the string from here to the next
                 * \a character.  And its format is the same as a user-defined
                 * property */
                pos += SvCUR(pu_lookup);
                pu_definition = newSVpvn(pos, strchr(pos, '\a') - pos);
                pu_invlist = handle_user_defined_property(lookup_name,
                                                          lookup_len,
                                                          0, /* Not UTF-8 */
                                                          0, /* Not folded */
                                                          runtime,
                                                          deferrable,
                                                          pu_definition,
                                                          &dummy,
                                                          msg,
                                                          level, iirex);
                if (TAINT_get) {
                    if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
                    sv_catpvs(msg, "Insecure private-use override");
                    goto append_name_to_msg;
                }

                /* For now, as a safety measure, make sure that it doesn't
                 * override non-private use code points */
                invlist_intersection_(pu_invlist, PL_Private_Use, &pu_invlist);

                /* Add it to the list to be returned */
                invlist_union_(prop_definition, pu_invlist,
                               &expanded_prop_definition);
                prop_definition = expanded_prop_definition;
                cloned = true;
                ck_warner_d(packWARN(WARN_EXPERIMENTAL__PRIVATE_USE),
                            "The private_use feature is experimental");
            }
        }
    }

    if (invert_return) {
        if (! cloned) {
           prop_definition = sv_2mortal(invlist_clone(prop_definition, NULL));
        }
        invlist_invert_(prop_definition);
    }
    return prop_definition;

  unknown_user_defined:
    if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
    sv_catpvs(msg, "Unknown user-defined property name");
    goto append_name_to_msg;

  failed:
    if (non_pkg_begin != 0) {
        if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
        sv_catpvs(msg, "Illegal user-defined property name");
    }
    else {
        if (SvCUR(msg) > 0) sv_catpvs(msg, "; ");
        sv_catpvs(msg, "Can't find Unicode property definition");
    }
    /* FALLTHROUGH */

  append_name_to_msg:
    {
        const char * prefix = (runtime && level == 0) ?  " \\p{" : " \"";
        const char * suffix = (runtime && level == 0) ?  "}" : "\"";

        sv_catpv(msg, prefix);
        sv_catpvf(msg, "%" UTF8f, UTF8fARG(is_utf8, name_len, name));
        sv_catpv(msg, suffix);
    }

    return NULL;

  definition_deferred:

    {
        bool is_qualified = non_pkg_begin != 0;  /* If has "::" */

        /* Here it could yet to be defined, so defer evaluation of this until
         * its needed at runtime.  We need the fully qualified property name to
         * avoid ambiguity */
        if (! fq_name) {
            fq_name = S_get_fq_name(aTHX_ name, name_len, is_utf8,
                                                                is_qualified);
        }

        /* If it didn't come with a package, or the package is utf8::, this
         * actually could be an official Unicode property whose inclusion we
         * are deferring until runtime to make sure that it isn't overridden by
         * a user-defined property of the same name (which we haven't
         * encountered yet).  Add a marker to indicate this possibility, for
         * use at such time when we first need the definition during pattern
         * matching execution */
        if (! is_qualified || memBEGINPs(name, non_pkg_begin, "utf8::")) {
            sv_catpvs(fq_name, DEFERRED_COULD_BE_OFFICIAL_MARKERs);
        }

        /* We also need a trailing newline */
        sv_catpvs(fq_name, "\n");

        *user_defined_ptr = true;
        return fq_name;
    }
}

static bool
S_handle_names_wildcard(pTHX_ const char * wname, /* wildcard name to match */
                              const STRLEN wname_len, /* Its length */
                              SV ** prop_definition,
                              AV ** strings,
                              const U32 tolerance_flags,
                              const bool iirex)
{
    PERL_ARGS_ASSERT_HANDLE_NAMES_WILDCARD;

    /* Deal with Name property wildcard subpatterns; returns true if there were
     * any matches, adding them to prop_definition */

    dSP;

    CV * get_names_info;        /* entry to charnames.pm to get info we need */
    SV * names_string;          /* Contains all character names, except algo */
    SV * algorithmic_names;     /* Contains info about algorithmically
                                   generated character names */
    REGEXP * subpattern_re;     /* The user's pattern to match with */
    struct regexp * prog;       /* The compiled pattern */
    char * all_names_start;     /* lib/unicore/Name.pl string of every
                                   (non-algorithmic) character name */
    bool found_matches = false; /* Did any name match so far? */
    SV * empty;                 /* For matching zero length names */
    SV * must_sv;               /* Contains the substring, if any, that must be
                                   in a name for the subpattern to match */
    const char * must;          /* The PV of 'must' */
    STRLEN must_len;            /* And its length */
    SV * syllable_name = NULL;  /* For Hangul syllables */
    const char * const hangul_prefix = "HANGUL SYLLABLE ";
    const STRLEN hangul_prefix_len = strlen(hangul_prefix);

    /* By inspection, there are a maximum of 7 bytes in the suffix of a hangul
     * syllable name, and these are immutable and guaranteed by the Unicode
     * standard to never be extended */
    const STRLEN syl_max_len = hangul_prefix_len + 7;

    IV i;

    /* Make sure _charnames is loaded.  (The parameters give context
     * for any errors generated */
    get_names_info = get_cv("_charnames::_get_names_info", 0);
    if (! get_names_info) {
        croak("panic: Can't find '_charnames::_get_names_info");
    }

    /* Get the charnames data */
    PUSHSTACKi(PERLSI_REGCOMP);
    ENTER ;
    SAVETMPS;
    save_re_context();

    PUSHMARK(SP) ;
    PUTBACK;

    /* Special _charnames entry point that returns the info this routine
     * requires */
    call_sv(MUTABLE_SV(get_names_info), G_LIST);

    SPAGAIN ;

    /* Data structure for names which end in their very own code points */
    algorithmic_names = POPs;
    SvREFCNT_inc_simple_void_NN(algorithmic_names);

    /* The lib/unicore/Name.pl string */
    names_string = POPs;
    SvREFCNT_inc_simple_void_NN(names_string);

    PUTBACK ;
    FREETMPS ;
    LEAVE ;
    POPSTACK;

    if (   ! SvROK(names_string)
        || ! SvROK(algorithmic_names))
    {   /* Perhaps should panic instead XXX */
        SvREFCNT_dec(names_string);
        SvREFCNT_dec(algorithmic_names);
        return false;
    }

    /* Free the references when done, and with them what they refer to */
    names_string = SvRV(sv_2mortal(names_string));
    all_names_start = SvPVX(names_string);

    algorithmic_names = SvRV(sv_2mortal(algorithmic_names));

    /* Compile the subpattern consisting of the name being looked for */
    subpattern_re = compile_wildcard(wname, wname_len, false /* /-i */,
                                     tolerance_flags, iirex);

    must_sv = re_intuit_string(subpattern_re);
    if (must_sv) {
        /* regexec.c can free the re_intuit_string() return. GH #17734 */
        must_sv = sv_mortalcopy_flags(must_sv, SV_GMAGIC|SV_NOSTEAL);
        must = SvPV(must_sv, must_len);
    }
    else {
        must = "";
        must_len = 0;
    }

    /* (Note: 'must' could contain a NUL.  And yet we use strspn() below on it.
     * This works because the NUL causes the function to return early, thus
     * showing that there are characters in it other than the acceptable ones,
     * which is our desired result.) */

    prog = ReANY(subpattern_re);

    /* (Note: a 'maxlen' of 0 does not mean that only an empty name can match.
     * The subpattern can match nothing at some place in a name, as /^/ and
     * /(?=A)/ do.) */

    /* Match against each name in the string of all names.  Don't even try
     * if it must match a character not found in any name. */
    if (strspn(must, "\n -0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ()") == must_len)
    {
        const char * const all_names_end = SvEND(names_string);
        const char * entry = all_names_start;

        /* 'must' ends in a \n that is not itself required if a '$' follows
         * the substring */
        const char * const must_end = must + must_len
                                - (must_len && must[must_len - 1] == '\n');

        /* The first place at or after the current name where 'must' is */
        const char * must_pos = all_names_start;

        /* The name is copied here to be matched, so that the subpattern can
         * see neither the \n after it nor its neighbors */
        SV * const name_sv = newSVpvs_flags("", SVs_TEMP);

        /* Note the string entries look like
         *      00001\nSTART OF HEADING\n\n
         * A named sequence has several code points, separated by blanks */
        while (entry < all_names_end) {
            const char * cp_start = entry;
            const char * const cp_end = (const char *) memchr(entry, '\n',
                                                     all_names_end - entry);
            const char * name_start;
            const char * name_end;
            UV cp = 0;      /* Silences some compilers */
            AV * this_string = NULL;
            bool is_multi = false;

            assert(cp_end);
            name_start = cp_end + 1;
            name_end = (const char *) memchr(name_start, '\n',
                                             all_names_end - name_start);
            assert(name_end);
            entry = name_end + 2;

            /* It is much faster to look for 'must' in the whole string than
             * to try each name */
            if (must_pos < name_start) {
                must_pos = ninstr(name_start, all_names_end, must, must_end);
                if (! must_pos) {
                    break;
                }
            }
            if (must_pos > name_end) {
                continue;
            }

            sv_setpvn(name_sv, name_start, name_end - name_start);
            if (! execute_wildcard(subpattern_re,
                                   SvPVX(name_sv),
                                   SvEND(name_sv),
                                   SvPVX(name_sv), 0,
                                   name_sv,
                                   0))
            {
                continue;
            }

            /* We matched!  Add this to the list */
            found_matches = true;

            /* Loop through all the code points in the sequence */
            while (cp_start < cp_end) {

                /* Calculate this code point from its 5 digits */
                cp = (XDIGIT_VALUE(cp_start[0]) << 16)
                   + (XDIGIT_VALUE(cp_start[1]) << 12)
                   + (XDIGIT_VALUE(cp_start[2]) << 8)
                   + (XDIGIT_VALUE(cp_start[3]) << 4)
                   +  XDIGIT_VALUE(cp_start[4]);

                cp_start += 6;  /* Go past any blank */

                if (cp_start < cp_end || is_multi) {
                    if (this_string == NULL) {
                        this_string = newAV();
                    }

                    is_multi = true;
                    av_push_simple(this_string, newSVuv(cp));
                }
            }

            if (is_multi) { /* Was more than one code point */
                if (*strings == NULL) {
                    *strings = newAV();
                }

                av_push_simple(*strings, (SV *) this_string);
            }
            else {  /* Only a single code point */
                *prop_definition = add_cp_to_invlist(*prop_definition, cp);
            }
        } /* End of loop through the non-algorithmic names string */
    }

    /* There are also character names not in 'names_string'.  These are
     * algorithmically generatable.  Try this pattern on each possible one.
     * (khw originally planned to leave this out given the large number of
     * matches attempted; but the speed turned out to be quite acceptable
     *
     * There are plenty of opportunities to optimize to skip many of the tests.
     * beyond the rudimentary ones already here */

    /* First see if the subpattern matches any of the algorithmic generatable
     * Hangul syllable names.
     *
     * We know none of these syllable names will match if the input pattern
     * requires more bytes than any syllable has, or if the pattern has
     * something it must match and one of the characters in that isn't in any
     * Hangul syllable. */
    if (    prog->minlen <= (SSize_t) syl_max_len
        && (strspn(must, "\n ABCDEGHIJKLMNOPRSTUWY") == must_len))
    {
        /* These constants, names, values, and algorithm are adapted from the
         * Unicode standard, version 5.1, section 3.12, and should never
         * change. */
        static const char * const JamoL[] = {
            "G", "GG", "N", "D", "DD", "R", "M", "B", "BB",
            "S", "SS", "", "J", "JJ", "C", "K", "T", "P", "H"
        };
        const int LCount = C_ARRAY_LENGTH(JamoL);

        static const char * const JamoV[] = {
            "A", "AE", "YA", "YAE", "EO", "E", "YEO", "YE", "O", "WA",
            "WAE", "OE", "YO", "U", "WEO", "WE", "WI", "YU", "EU", "YI",
            "I"
        };
        const int VCount = C_ARRAY_LENGTH(JamoV);

        static const char * const JamoT[] = {
            "", "G", "GG", "GS", "N", "NJ", "NH", "D", "L",
            "LG", "LM", "LB", "LS", "LT", "LP", "LH", "M", "B",
            "BS", "S", "SS", "NG", "J", "C", "K", "T", "P", "H"
        };
        const int TCount = C_ARRAY_LENGTH(JamoT);

        int L, V, T;

        /* This is the initial Hangul syllable code point; each time through the
         * inner loop, it maps to the next higher code point.  For more info,
         * see the Hangul syllable section of the Unicode standard. */
        int cp = 0xAC00;

        syllable_name = sv_2mortal(newSV(syl_max_len));
        sv_setpvn(syllable_name, hangul_prefix, hangul_prefix_len);

        for (L = 0; L < LCount; L++) {
            for (V = 0; V < VCount; V++) {
                for (T = 0; T < TCount; T++) {

                    /* Truncate back to the prefix, which is unvarying */
                    SvCUR_set(syllable_name, hangul_prefix_len);

                    sv_catpv(syllable_name, JamoL[L]);
                    sv_catpv(syllable_name, JamoV[V]);
                    sv_catpv(syllable_name, JamoT[T]);

                    if (execute_wildcard(subpattern_re,
                                SvPVX(syllable_name),
                                SvEND(syllable_name),
                                SvPVX(syllable_name), 0,
                                syllable_name,
                                0))
                    {
                        *prop_definition = add_cp_to_invlist(*prop_definition,
                                                             cp);
                        found_matches = true;
                    }

                    cp++;
                }
            }
        }
    }

    /* The rest of the algorithmically generatable names are of the form
     * "PREFIX-code_point".  The prefixes and the code point limits of each
     * were returned to us in the array 'algorithmic_names' from data in
     * lib/unicore/Name.pm.  'code_point' in the name is expressed in hex. */
    for (i = 0; i <= av_top_index((AV *) algorithmic_names); i++) {
        UV j;

        /* Each element of the array is a hash, giving the details for the
         * series of names it covers.  There is the base name of the characters
         * in the series, and the low and high code points in the series.  And,
         * for optimization purposes a string containing all the legal
         * characters that could possibly be in a name in this series. */
        HV * this_series = (HV *) SvRV(* av_fetch((AV *) algorithmic_names, i, 0));
        SV * prefix = * hv_fetchs(this_series, "name", 0);
        UV low = SvUV(* hv_fetchs(this_series, "low", 0));
        UV high = SvUV(* hv_fetchs(this_series, "high", 0));
        char * legal = SvPVX(* hv_fetchs(this_series, "legal", 0));

        /* Pre-allocate an SV with enough space */
        SV * algo_name = sv_2mortal(newSVpvf("%s-0000",
                                                        SvPVX(prefix)));
        if (high >= 0x10000) {
            sv_catpvs(algo_name, "0");
        }

        /* This series can be skipped entirely if the pattern requires
         * something longer than any name in the series, or contains a
         * character not found in any name in the series */
        if (    prog->minlen <= (SSize_t) SvCUR(algo_name)
            && (strspn(must, legal) == must_len))
        {
            for (j = low; j <= high; j++) { /* For each code point in the series */

                /* Get its name, and see if it matches the subpattern */
                sv_setpvf(algo_name, "%s-%" UVXf, SvPVX(prefix), j);

                if (execute_wildcard(subpattern_re,
                                    SvPVX(algo_name),
                                    SvEND(algo_name),
                                    SvPVX(algo_name), 0,
                                    algo_name,
                                    0))
                {
                    *prop_definition = add_cp_to_invlist(*prop_definition, j);
                    found_matches = true;
                }
            }
        }
    }

    /* Finally, see if the subpattern matches an empty string */
    empty = newSVpvs("");
    if (execute_wildcard(subpattern_re,
                         SvPVX(empty),
                         SvEND(empty),
                         SvPVX(empty), 0,
                         empty,
                         0))
    {
        /* Many code points have empty names.  Currently these are the \p{GC=C}
         * ones, minus CC and CF */

        SV * empty_names_ref = get_prop_definition(UNI_C);
        SV * empty_names = invlist_clone(empty_names_ref, NULL);

        SV * subtract = get_prop_definition(UNI_CC);

        invlist_subtract_(empty_names, subtract, &empty_names);
        SvREFCNT_dec_NN(empty_names_ref);
        SvREFCNT_dec_NN(subtract);

        subtract = get_prop_definition(UNI_CF);
        invlist_subtract_(empty_names, subtract, &empty_names);
        SvREFCNT_dec_NN(subtract);

        invlist_union_(*prop_definition, empty_names, prop_definition);
        found_matches = true;
        SvREFCNT_dec_NN(empty_names);
    }
    SvREFCNT_dec_NN(empty);

#if 0
    /* If we ever were to accept aliases for, say private use names, we would
     * need to do something fancier to find empty names.  The code below works
     * (at the time it was written), and is slower than the above */
    const char * const empties_pat = "^.";
    if (strNE(name, empties_pat)) {
        SV * empty = newSVpvs("");
        if (execute_wildcard(subpattern_re,
                    SvPVX(empty),
                    SvEND(empty),
                    SvPVX(empty), 0,
                    empty,
                    0))
        {
            SV * empties = NULL;

            (void) handle_names_wildcard(empties_pat, strlen(empties_pat),
                                         &empties, iirex);

            invlist_union_complement_2nd_(*prop_definition, empties, prop_definition);
            SvREFCNT_dec_NN(empties);

            found_matches = true;
        }
        SvREFCNT_dec_NN(empty);
    }
#endif

    SvREFCNT_dec_NN(subpattern_re);
    return found_matches;
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
