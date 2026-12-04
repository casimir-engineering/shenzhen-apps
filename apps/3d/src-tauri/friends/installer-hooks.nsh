; Shenzhen Friends in the Windows installer (docs/FRIENDS.md § Tauri, ADR 0015 § 14, § 15). The app runs the helper
; from a per-user copy, never from here, so this install replaces szfriends-helper.exe even while a helper runs. Once
; the new one is in place, it asks a running older helper to step aside through the protocol's handover: that helper
; finishes what it is doing and leaves, and the next app to open Friends starts the new one. Nothing is stopped by
; name or process id, and a helper that is the same build or newer is left alone.
;
; Friends' firewall rules: people on the same private network can find this PC only when Windows Firewall lets them
; connect to Friends, TCP for its listeners and UDP for its fast connections (Friends protocol 3, ADR 0028). This
; per-user install cannot add rules itself, so it asks Windows once for both (User Account Control shows the Windows
; Command Processor, from Microsoft, running netsh); declined, Friends still reaches every friend over the internet, and
; Nearby offers the same step again (Allow on Private Networks). Someone who allowed the TCP rule of an earlier version
; is asked once more, for both. The rules' ports and name are szfriends-core's (nearby/firewall.rs: FRIENDS_PORTS,
; RULE_NAME, protocol_rule_arguments, delete_arguments); windows-installer-check.mjs checks they match.
!define SZF_RULE_NAME "Shenzhen Friends (people nearby)"
!define SZF_RULE_DELETE 'advfirewall firewall delete rule name="${SZF_RULE_NAME}"'
!define SZF_RULE_ADD 'advfirewall firewall add rule name="${SZF_RULE_NAME}" dir=in action=allow protocol=TCP localport=48250-48257 remoteip=localsubnet profile=private,domain'
!define SZF_RULE_ADD_UDP 'advfirewall firewall add rule name="${SZF_RULE_NAME}" dir=in action=allow protocol=UDP localport=48250-48257 remoteip=localsubnet profile=private,domain'
!define SZF_ASKED_KEY "Software\shenzhen3d\Shenzhen Friends"

!macro NSIS_HOOK_POSTINSTALL
  nsExec::Exec '"$INSTDIR\szfriends-helper.exe" --handover'
  Pop $0
  ; Asked once per person ("2": both rules): an update, or a run after a "No", does not ask again (Nearby can). A
  ; rule there from an earlier version ("1", or no answer recorded) is TCP alone: asked once more, for both.
  nsExec::Exec '"$SYSDIR\netsh.exe" advfirewall firewall show rule name="${SZF_RULE_NAME}"'
  Pop $0
  ReadRegStr $1 HKCU "${SZF_ASKED_KEY}" "FirewallAsked"
  IfSilent szf_rule_done
  StrCmp $1 "2" szf_rule_done
  StrCmp $0 "0" szf_rule_ask
  StrCmp $1 "1" szf_rule_done
  szf_rule_ask:
  WriteRegStr HKCU "${SZF_ASKED_KEY}" "FirewallAsked" "2"
  ; One confirmation: cmd /s keeps the quotes inside; the old rule goes first, so nothing is listed twice.
  ExecShellWait "runas" "$SYSDIR\cmd.exe" '/d /s /c ""$SYSDIR\netsh.exe" ${SZF_RULE_DELETE} & "$SYSDIR\netsh.exe" ${SZF_RULE_ADD} & "$SYSDIR\netsh.exe" ${SZF_RULE_ADD_UDP}"' SW_HIDE
  szf_rule_done:
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  ; The rules go with the app (one delete removes both), when someone removes it by hand (an update's silent run
  ; keeps them).
  IfSilent szf_unrule_done
  nsExec::Exec '"$SYSDIR\netsh.exe" advfirewall firewall show rule name="${SZF_RULE_NAME}"'
  Pop $0
  StrCmp $0 "0" 0 szf_unrule_done
  ExecShellWait "runas" "$SYSDIR\netsh.exe" '${SZF_RULE_DELETE}' SW_HIDE
  DeleteRegValue HKCU "${SZF_ASKED_KEY}" "FirewallAsked"
  szf_unrule_done:
!macroend
