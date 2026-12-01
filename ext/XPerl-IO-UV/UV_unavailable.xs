#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

MODULE = XPerl::IO::UV PACKAGE = XPerl::IO::UV
PROTOTYPES: DISABLE

bool
_available()
  CODE:
    RETVAL = FALSE;
  OUTPUT: RETVAL

SV *
_libuv_version()
  CODE:
    RETVAL = newSV(0);
  OUTPUT: RETVAL
