#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

MODULE = XPerl::Async::IO::UV PACKAGE = XPerl::Async::IO::UV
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

bool
_process_available()
  CODE:
    RETVAL = FALSE;
  OUTPUT: RETVAL
