use strict; use DynaLoader;
my $h = DynaLoader::dl_load_file($ARGV[0]) or die DynaLoader::dl_error();
my $s = DynaLoader::dl_find_symbol($h, "perch_stream") or die "missing";
DynaLoader::dl_install_xsub("main::stream", $s);
stream();
