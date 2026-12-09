use strict; use warnings;
my ($in,$out)=@ARGV;
open my $fh,'<:raw',$in or exit 1; local $/; my $d=<$fh>; close $fh;
my $pe=unpack('V',substr($d,0x3c,4));
substr($d,$pe,4) eq "PE\0\0" or exit 2;
my $nsec=unpack('v',substr($d,$pe+6,2)); my $optsz=unpack('v',substr($d,$pe+20,2));
my $opt=$pe+24; my $magic=unpack('v',substr($d,$opt,2));
my $dd=$opt+($magic==0x20b?112:96);
my $rsrc=unpack('V',substr($d,$dd+16,4)) or exit 3;
my @s; for my $i(0..$nsec-1){my $o=$opt+$optsz+$i*40; my($vs,$va,$rs,$rp)=unpack('VVVV',substr($d,$o+8,16)); push @s,[$va,($vs>$rs?$vs:$rs),$rp];}
sub r2o{my $r=shift; for(@s){return $r-$_->[0]+$_->[2] if $r>=$_->[0] && $r<$_->[0]+$_->[1]} die "rva"}
my $rb=r2o($rsrc);
sub ents{my $o=shift; my($n,$i)=unpack('vv',substr($d,$o+12,4)); map{[unpack('VV',substr($d,$o+16+$_*8,8))]}0..$n+$i-1}
sub leaf{my $t=shift; while($t&0x80000000){my @e=ents($rb+($t&0x7fffffff)); $t=$e[0][1]} my($r,$z)=unpack('VV',substr($d,$rb+$t,8)); substr($d,r2o($r),$z)}
my(%ic,$grp);
for my $t(ents($rb)){ next if $t->[0]&0x80000000; my $sub=$rb+($t->[1]&0x7fffffff);
  if($t->[0]==3){ for my $n(ents($sub)){ $ic{$n->[0]}=leaf($n->[1]) unless $n->[0]&0x80000000 } }
  if($t->[0]==14 && !defined $grp){ my @n=ents($sub); $grp=leaf($n[0][1]) if @n } }
defined $grp or exit 4;
my $cnt=unpack('v',substr($grp,4,2)); my $best;
for my $i(0..$cnt-1){ my @f=unpack('CCCCvvVv',substr($grp,6+$i*14,14)); next unless exists $ic{$f[7]};
  my $w=$f[0]||256; my $k=$w*100+$f[5]; $best=[$k,\@f] if !$best || $k>$best->[0] }
$best or exit 5; my @f=@{$best->[1]}; my $img=$ic{$f[7]};
open my $o,'>:raw',$out or exit 6;
if(substr($img,0,4) eq "\x89PNG"){ print $o $img } else { print $o pack('vvv',0,1,1).pack('CCCCvvVV',@f[0..5],length $img,22).$img }
close $o;
