@tool
class_name GSPunishmentSubject
extends GSSimPunishmentSubject

## How a [GSPunishment]'s subject is spelled, so two servers spell it the same way.
##
## [b]A subject is an opaque string and that is the problem this solves.[/b] Opaque is
## right — a deployment keys punishments on GameSpice User's pseudonymous id, an account uid or
## a device id, and this addon must not care which — but "opaque" and "however each caller
## felt like writing it" are not the same thing. A ban filed against
## [code]1.2.3.4[/code] and a check for [code]ip:1.2.3.4:51234[/code] are two strings that
## never meet, and nothing errors: the ban is in the file, the player walks in, and the
## moderator is told the system works.
##
## [codeblock]
## GSPunishmentSubject.for_uid("backbone:abc")     # "uid:backbone:abc"
## GSPunishmentSubject.for_address("1.2.3.4:5123") # "ip:1.2.3.4"   (port dropped)
## GSPunishmentSubject.is_address("ip:1.2.3.4")    # true
## [/codeblock]
##
## Anything already carrying a prefix is left alone, and anything with no prefix at all is
## still a legal subject — a deployment that has always written bare uids keeps working.

## Prefix for an account, a pseudonymous id, or a device id. Whatever a person is.
const PREFIX_UID := "uid:"

## Prefix for a network address. Whatever a machine is.
const PREFIX_IP := "ip:"

## Addresses that are never a sensible punishment subject.
##
## Banning loopback locks the operator out of their own listen server and is almost always
## a mistyped argument — the same refusal [method GSBanManager.ban_address] makes in
## GameSpice Server, for the same reason.
const NEVER_BANNABLE := ["127.0.0.1", "::1", "localhost"]


## Strips a scheme, a path and a port, and returns the bare host.
##
