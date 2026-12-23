#!/bin/zsh -f
# When does an interactive shell wrap itself in term-capture?
zmodload zsh/zpty
here=${0:A:h}
t=$(mktemp -d) fails=0
trap 'rm -rf $t' EXIT
print '#!/bin/sh\necho WRAPPED' >$t/bin; chmod +x $t/bin

# check NAME EXPECTED ROOTPLEX_RECORDING; @TTY@ becomes the shell's own TTY.
check() {
  local out line
  zpty p "TERMPLEX_CAPTURE_BIN=$t/bin TERMPLEX_CAPTURE=1 zsh -f -i -c 'export ROOTPLEX_RECORDING=\${1/@TTY@/\$TTY}; source $here/termplex-capture.zsh; echo PLAIN' zsh '$3'"
  while zpty -r p line; do out+=$line; done
  zpty -d p
  if [[ $out == *$2* ]]; then print "ok   $1"; else print "FAIL $1: ${(q)out}"; ((++fails)); fi
}
sleep 0 & dead=$!; wait $dead
check 'ordinary shell' WRAPPED ''
check 'recorded by the server' PLAIN "$$:@TTY@"
check 'other TTY, such as tmux in a recorded pane' WRAPPED "$$:/dev/ttys999"
check 'recorder has died' WRAPPED "$dead:@TTY@"
check 'malformed' WRAPPED '@TTY@'
exit $((fails > 0))
