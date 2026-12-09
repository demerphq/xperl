MODULE = XS::APItest::PtrTable  PACKAGE = XS::APItest::PtrTable PREFIX = ptr_table_

void
ptr_table_new(classname)
const char * classname
    PPCODE:
    PUSHs(sv_setref_pv(sv_newmortal(), classname, (void*)ptr_table_new()));

void
DESTROY(table)
XS::APItest::PtrTable table
    CODE:
    ptr_table_free(table);

void
ptr_table_store(table, from, to)
XS::APItest::PtrTable table
SVREF from
SVREF to
   CODE:
   ptr_table_store(table, from, to);

UV
ptr_table_fetch(table, from)
XS::APItest::PtrTable table
SVREF from
   CODE:
   RETVAL = PTR2UV(ptr_table_fetch(table, from));
   OUTPUT:
   RETVAL

UV
ptr_table_fetch_or_store(table, from, to)
XS::APItest::PtrTable table
SVREF from
SVREF to
   CODE:
   RETVAL = PTR2UV(ptr_table_fetch_or_store(table, from, to));
   OUTPUT:
   RETVAL

UV
ptr_table_count(table)
XS::APItest::PtrTable table
   CODE:
   RETVAL = ptr_table_count(table);
   OUTPUT:
   RETVAL

void
ptr_table_walk(table)
XS::APItest::PtrTable table
   PREINIT:
   AV *pairs;
   PPCODE:
   pairs = newAV_mortal();
   ptr_table_walk(table, S_ptr_table_visit_collect, pairs);
   EXTEND(SP, av_count(pairs));
   for (SSize_t i = 0; i < (SSize_t)av_count(pairs); i++)
       PUSHs(*av_fetch(pairs, i, FALSE));

void
ptr_table_point_home(table)
XS::APItest::PtrTable table
   CODE:
   ptr_table_walk(table, S_ptr_table_visit_point_home, NULL);

void
ptr_table_split(table)
XS::APItest::PtrTable table
