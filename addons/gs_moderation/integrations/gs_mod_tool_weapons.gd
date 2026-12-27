extends RefCounted

## The weapon half of [GSModToolCommands]: reading `give` lines, `list_weapons` and Tab.
## One typed console line at a time, so it is not in the hot list.


## The `[weapon, attachment...]` codenames a `give` or `give_to` line asks for.
static func give_words(c: GSModToolCommands, ctx: Object, role: String, args: PackedStringArray) -> GSResult:
	var words := Array(args)
	if role == "give_to":
		return _parse(c, words.slice(1))
	# `give @me rifle` still means what it says.
	if words.size() > 1 and str(words[0]).to_lower() in ["@me", "@self"]:
		words.remove_at(0)
	if ctx.get("session") == null:
		return GSResult.fail(
			GSError.CODE_INVALID, "The console has no body to give to. Use %s." % c.command_name("give_to")
		)
	return _parse(c, words)


static func reply_list(c: GSModToolCommands, ctx: Object) -> void:
	var items := _codenames(c.items_fn)
	if items.is_empty():
		ctx.call("reply", "There are no weapons to list.")
		return

	var lines := PackedStringArray()
	for item in items:
		var shown := _shown(c.item_name_fn, item)
		lines.append(item if shown == "" else "%s - %s" % [item, shown])
	ctx.call("reply_lines", lines)

	var attachments := _codenames(c.attachments_fn)
	if not attachments.is_empty():
		ctx.call("reply", "Attachments: %s" % ", ".join(attachments))


static func summary(rest: Array) -> String:
	if rest.size() < 2:
		return "given %s" % str(rest[0])
	return "given %s with %s" % [str(rest[0]), ", ".join(PackedStringArray(rest.slice(1)))]


## Tab for the weapon and attachment arguments. The whole list when nothing starts with
## [param partial], so Tab still cycles through it.
static func complete(c: GSModToolCommands, role: String, partial: String, index: int) -> PackedStringArray:
	if role == "list_weapons":
		return PackedStringArray()
	var is_weapon := index == (0 if role == "give" else 1)
	var codenames := _codenames(c.items_fn if is_weapon else c.attachments_fn)
	var name_fn := c.item_name_fn if is_weapon else c.attachment_name_fn
	var typed := _plain(partial)
	var out := PackedStringArray()

	for codename in codenames:
		if typed == "" or _plain(codename).begins_with(typed) or _plain(_shown(name_fn, codename)).begins_with(typed):
			out.append(codename)

	return codenames if out.is_empty() else out


## Without [member GSModToolCommands.items_fn] there is no telling weapon from attachment,
## and the whole text is the item.
static func _parse(c: GSModToolCommands, words: Array) -> GSResult:
	var items := _codenames(c.items_fn)
	if items.is_empty():
		return GSResult.success([" ".join(words)])

	var weapon := _longest_match(words, 0, items, c.item_name_fn)
	if weapon.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "There is no weapon called %s. %s lists them." % [
			" ".join(words), c.command_name("list_weapons"),
		])

	var out: Array = [weapon[0]]
	var at: int = weapon[1]
	if at < words.size() and not c.attachments_fn.is_valid():
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "This game has no weapon attachments.")

	var attachments := _codenames(c.attachments_fn)
	while at < words.size():
		var found := _longest_match(words, at, attachments, c.attachment_name_fn)
		if found.is_empty():
			return GSResult.fail(GSError.CODE_INVALID, "There is no attachment called %s." % str(words[at]))
		out.append(found[0])
		at = found[1]

	return GSResult.success(out)


## `[codename, index after it]` for the most words from [param from] that name one of
## [param codenames], by codename or shown name; empty when none do.
static func _longest_match(words: Array, from: int, codenames: PackedStringArray, name_fn: Callable) -> Array:
	for end in range(words.size(), from, -1):
		var typed := _plain(" ".join(words.slice(from, end)))
		# A codename wins over another entry's shown name.
		for codename in codenames:
			if _plain(codename) == typed:
				return [codename, end]
		for codename in codenames:
			if _plain(_shown(name_fn, codename)) == typed:
				return [codename, end]

	return []


static func _codenames(source: Callable) -> PackedStringArray:
	return PackedStringArray(source.call()) if source.is_valid() else PackedStringArray()


static func _shown(name_fn: Callable, codename: String) -> String:
	return str(name_fn.call(codename)) if name_fn.is_valid() else ""


## Lower case without spaces, `_` or `-`, so `Desert Eagle` and `desert_eagle` are one.
static func _plain(text: String) -> String:
	return text.to_lower().replace(" ", "").replace("_", "").replace("-", "")
