module main

import regex
import elliotchance.vsql.vsql

// settings_table has the settings that were set, which only exist in the
// database. A setting that isn't in it has its default (see default_settings).
// Each is a name with its value as text.
const settings_table = 'CREATE TABLE settings (
	name VARCHAR NOT NULL,
	setting VARCHAR NOT NULL,
	PRIMARY KEY (name)
)'

// tracklists_prefix is the start of the names of the settings of the fields of
// a mix that are set from its tracklist on 1001Tracklists. For each field
// there is "1001tracklists_<field>", which is what it's set to (text with
// variables of the tracklist, see tracklist_variables), and
// "1001tracklists_<field>_enabled", which is if it's set at all. So a field
// that isn't set keeps what it would be set to.
const tracklists_prefix = '1001tracklists_'

const enabled_suffix = '_enabled'

// mixnerd_templates are the defaults of the fields that are set from a
// tracklist, which are mostly what MixNerd sets: the title is the name, the
// album is the date and the name, the artist and the album artist are both the
// artist, the comment is the short link, the cover is the artwork and the date
// is only the year. The
// rest are the variables of the same name. They are the only ones that are
// enabled by default.
const mixnerd_templates = {
	'file_grouping':     '\${import_source}'
	'file_artist':       '\${import_artist}'
	'file_album_artist': '\${import_artist}'
	'file_title':        '\${import_title}'
	'file_album':        '\${import_date} \${import_title}'
	'file_date':         '\${import_year}'
	'file_genre':        '\${import_genre}'
	'file_comment':      '\${import_short_url}'
	'file_cover':        '\${import_cover}'
	'title':        '\${import_title}'
	'full_title':   '\${import_full_title}'
	'artist':       '\${import_artist}'
	'date':         '\${import_date}'
	'source':       '\${import_source}'
	'genre':        '\${import_genre}'
	'duration':     '\${import_duration}'
	'episode':      '\${import_episode}'
	'location':     '\${import_location}'
	'tracklist':    '\${import_tracklist}'
}

// Setting is a setting with its value.
struct Setting {
	name  string
	value string
}

// TracklistField is a field of a mix that can be set from a tracklist, with
// what it's set to and if it is.
struct TracklistField {
	field    string
	template string
	enabled  bool
}

// TracklistVariable is what a tracklist has that the value of a setting can
// have in it, as ${name}.
struct TracklistVariable {
	name        string
	description string
	example     string
}

// tracklist_variables are what is read from the page of a tracklist (see
// tracklist_values). Each starts with import_, so that it's not taken for a
// field of a mix (such as mix_artist, which a file name has, see
// file_name_variables). The rest of one is the field that it's usually for
// (such as import_source for mix_source), or what the page has (such as
// import_url).
const tracklist_variables = [
	TracklistVariable{'import_artist', 'The artist, from the title of the tracklist.', 'Sound Quelle'},
	TracklistVariable{'import_title', 'The title of the mix: the title of the tracklist without the artist, the location and the date. It usually has the source, the episode and a subtitle. It is what is before the date if the title is not "<artist> - <name> <date>" (or with @), and the whole title without a date. A source with an alias has the alias in its place (see the source aliases).', 'Colorcast 291'},
	TracklistVariable{'import_episode', 'The episode, which is the number at the end of the name (or after "Episode", "Ep." or "#"). A number that looks like a year (such as "Ibiza 2026") is not one, unless it is said to be an episode. What is before the first comma is first, as what is after it is a subtitle.', '291'},
	TracklistVariable{'import_location', 'Where a set at an event was played, which is what is after the @ of "<artist> - <name> @ <location> <date>", or after the first comma (not in brackets) of "<artist> @ <name>, <location> <date>". If the title ends with brackets that have a comma in them, it is what is in them without a date. It is empty for any other title.', 'Ziggo Dome Amsterdam, Netherlands'},
	TracklistVariable{'import_date', 'The date, from the title.', '2026-10-15'},
	TracklistVariable{'import_year', 'The year of the date.', '2026'},
	TracklistVariable{'import_source', 'The source (the radio show or the event) that the name has, such as A State Of Trance rather than the stage or the venue that the title also links to, or else the first, or the name of its alias (see the source aliases).', 'Colorcast'},
	TracklistVariable{'import_genre', 'The styles of music.', 'Trance, Progressive'},
	TracklistVariable{'import_track_count', 'How many tracks it has.', '17'},
	TracklistVariable{'import_tracklist', 'The tracks, one per line as a tracklist is written. A track without a time on the page has the time of the same track in the tracklist the mix has, or else an estimate.', '[01:02:03] 7. Artist - Title (Version) [Label]'},
	TracklistVariable{'import_full_title', 'The whole title of the tracklist as it is, without any change.', 'Sound Quelle - Colorcast 291 2026-10-15'},
	TracklistVariable{'import_url', 'The address of the page of the tracklist.', 'https://www.1001tracklists.com/tracklist/…'},
	TracklistVariable{'import_short_url', 'The short link of the tracklist.', 'https://1001.tl/1u7zqrvk'},
	TracklistVariable{'import_cover', 'The address of the image of the cover (the artwork).', 'https://cdn.1001tracklists.com/images/…'},
	TracklistVariable{'import_duration', 'How long it is, as the site shows it.', '1:59:47'},
]

// tracklist_setting_fields are the fields of a mix that can be set from a
// tracklist, which are the fields that the edit page of a mix has, in their
// order.
fn tracklist_setting_fields() []string {
	return edit_fields(mixes_kind.registry()).map(it.short_name())
}

// default_settings are all of the settings, in their order, with their
// defaults: where organize moves the files to (see organize.v), and then the
// fields that are set from a tracklist.
fn default_settings() []Setting {
	mut settings := [Setting{root_dir_setting, ''}, Setting{file_name_setting, default_file_name},
		Setting{move_globs_setting, ''}, Setting{remove_empty_dirs_setting, 'false'},
		Setting{cover_file_setting, 'false'}, Setting{ignore_labels_setting, ''},
		Setting{comment_labels_setting, default_comment_labels},
		Setting{genre_tags_setting, default_genre_tags}, Setting{source_aliases_setting, ''}]
	for kind in kinds {
		settings << Setting{default_query_setting(kind.name), kind.app_query()}
	}
	for field in tracklist_setting_fields() {
		settings << Setting{tracklists_prefix + field, mixnerd_templates[field] or { '' }}
		settings << Setting{tracklists_prefix + field + enabled_suffix, (field in mixnerd_templates).str()}
	}

	return settings
}

// find_settings is all of the settings, in their order, with what they are.
fn find_settings(db_path string) ![]Setting {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	mut set := map[string]string{}
	for row in db.query('SELECT name, setting FROM settings')! {
		set[row.get_string('NAME')!] = row.get_string('SETTING')!
	}

	return default_settings().map(Setting{it.name, set[it.name] or { it.value }})
}

// setting_value is the value of a setting, which is ready to be stored: a
// value that is true or false is "true" or "false". It's an error for what
// isn't a setting or isn't a value of it.
fn setting_value(set SetArg) !string {
	names := default_settings().map(it.name)
	if set.field !in names {
		return error('"${set.field.replace('_', '-')}" is not a setting, they are listed by: turnip settings')
	}
	if set.field == root_dir_setting {
		return check_root_dir(set.value)!
	}
	if set.field == file_name_setting {
		check_file_name(set.value)!
		return set.value
	}
	if set.field == ignore_labels_setting {
		return set.value
	}
	if set.field == source_aliases_setting {
		parse_source_aliases(set.value)!
		return set.value
	}
	if set.field == move_globs_setting {
		check_move_globs(set.value)!
		return set.value
	}
	if set.field == comment_labels_setting {
		for line in set.value.split_into_lines() {
			if line.trim_space() != '' {
				regex.regex_opt(line.trim_space()) or {
					return error('"${line.trim_space()}" is not a regular expression: ${err.msg()}')
				}
			}
		}
		return set.value
	}
	if set.field.starts_with(default_query_prefix) {
		value := set.value.trim_space()
		if !is_select(value) {
			return error('the default query of a tab has to be a whole SELECT, such as: ${(kind_of(set.field.all_after(default_query_prefix)) or {
				mixes_kind
			}).app_query().replace('\n', ' ')}')
		}
		return value
	}
	if set.field == genre_tags_setting {
		value := set.value.trim_space()
		if value !in genre_tags_options.map(it.value) {
			return error('"${value}" is not a value of genre-tags, which is one of: ${genre_tags_options.map(it.value).join(', ')}')
		}
		return value
	}
	if is_bool_setting(set.field) {
		return parse_set_bool(SetArg{set.field.replace('_', '-'), set.value})!.str()
	}
	check_template_names(set.value)!

	return set.value
}

// is_bool_setting is if a setting is true or false.
fn is_bool_setting(name string) bool {
	return name.ends_with(enabled_suffix)
		|| name in [cover_file_setting, remove_empty_dirs_setting]
}

// update_settings sets settings. Nothing is changed if any of it is wrong.
fn update_settings(db_path string, sets []SetArg) ! {
	// The last of the same setting is the one that is set.
	mut values := map[string]string{}
	for set in sets {
		values[set.field] = setting_value(set)!
	}
	// What a tracklist sets has to run in the database (with each variable
	// empty), as its expressions can use the functions of the database.
	templates := tracklist_setting_fields().map(tracklists_prefix + it)
	for name, value in values {
		if name in templates {
			render_template(value, map[string]string{}, db_path)!
		}
	}
	// The expressions of a file name have to run in the database, as they can
	// use its functions.
	if template := values[file_name_setting] {
		expression_values(db_path, template, map[string]string{}) or {
			return error('file-name: ${err.msg()}')
		}
	}
	// A default query has to run.
	for name, value in values {
		if name.starts_with(default_query_prefix) {
			run_query(db_path, value) or {
				return error('${name.replace('_', '-')}: ${err.msg()}')
			}
		}
	}

	mut rules := LabelRules{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		before := label_rules(mut db)!

		for name, value in values {
			mut delete := db.prepare('DELETE FROM settings WHERE name = ?')!
			delete.query({
				'?1': vsql.new_varchar_value(name)
			})!
			mut insert := db.prepare('INSERT INTO settings (name, setting) VALUES (?, ?)')!
			insert.query({
				'?1': vsql.new_varchar_value(name)
				'?2': vsql.new_varchar_value(value)
			})!
		}
		// Where each mix would be moved to is from them.
		if root_dir_setting in values || file_name_setting in values {
			set_new_paths(mut db, none)!
		}
		rules = label_rules(mut db)!.with_uncommented(before)
	}
	// What the database has already is changed to what the rules of labels
	// say now.
	if ignore_labels_setting in values || comment_labels_setting in values {
		cleanup, writes := apply_label_rules(db_path, rules, false)!
		for line in label_cleanup_lines(cleanup, writes, false) {
			println(line)
		}
	}
}

// dry_run_settings is what setting the settings would change of what the
// database has (see apply_label_rules), without changing anything.
fn dry_run_settings(db_path string, sets []SetArg) ![]string {
	mut values := map[string]string{}
	for set in sets {
		values[set.field] = setting_value(set)!
	}
	if ignore_labels_setting !in values && comment_labels_setting !in values {
		return []string{}
	}
	mut current := map[string]string{}
	for setting in find_settings(db_path)! {
		current[setting.name] = setting.value
	}
	before := label_rules_of(current)
	for name, value in values {
		current[name] = value
	}
	cleanup, writes := apply_label_rules(db_path, label_rules_of(current).with_uncommented(before),
		true)!

	return label_cleanup_lines(cleanup, writes, true)
}

// tracklist_fields are the fields of a mix that can be set from a tracklist,
// with what the settings say about them.
fn tracklist_fields(settings []Setting) []TracklistField {
	mut values := map[string]string{}
	for setting in settings {
		values[setting.name] = setting.value
	}

	return tracklist_setting_fields().map(TracklistField{
		field:    it
		template: values[tracklists_prefix + it] or { '' }
		enabled:  (values[tracklists_prefix + it + enabled_suffix] or { '' }) == 'true'
	})
}

// TemplatePart is a piece of the value of a setting: text as it is, a variable
// (such as \${import_title}), or an expression of SQL (such as
// \${{ UPPER(import_title) }}), which has the variables as columns, and the
// fields of the mix as they are now (see expression_fields).
struct TemplatePart {
	text       string
	variable   string
	expression string
}

// template_parts are the pieces of the value of a setting, in their order. A
// "\${" without its end is text.
fn template_parts(template string) []TemplatePart {
	mut parts := []TemplatePart{}
	mut rest := template
	for {
		i := rest.index('\${') or { break }
		if i > 0 {
			parts << TemplatePart{
				text: rest[..i]
			}
		}
		if rest[i..].starts_with('\${{') {
			end := rest.index_after('}}', i + 3) or { break }
			parts << TemplatePart{
				expression: rest[i + 3..end].trim_space()
			}
			rest = rest[end + 2..]
		} else {
			end := rest.index_after('}', i + 2) or { break }
			parts << TemplatePart{
				variable: rest[i + 2..end]
			}
			rest = rest[end + 1..]
		}
	}
	if rest != '' {
		parts << TemplatePart{
			text: rest
		}
	}

	return parts
}

// template_names are the variables of the value of a setting, which are what
// is in each \${...} that isn't an expression.
fn template_names(template string) []string {
	return template_parts(template).filter(it.variable != '').map(it.variable)
}

// has_values is if the value of a setting has any variable or expression, so
// that it's only from the tracklist.
fn has_values(template string) bool {
	return template_parts(template).any(it.variable != '' || it.expression != '')
}

// expression_fields are the fields of a mix (such as file_comment) that the
// expressions of the value of a setting may have as columns, which are the ones
// whose names are in them. A column of what is imported starts with import_, so
// none is the same as one of them.
fn expression_fields(template string) []string {
	expressions := template_parts(template).map(it.expression).filter(it != '').join(' ').to_lower()
	if expressions == '' {
		return []
	}

	return file_name_variables().filter(expressions.contains(it))
}

// add_mix_fields adds the fields of a mix (by its ID) that the expressions of
// the enabled fields have to values, as they are before anything is set, so that
// a field can be set from what it was.
fn add_mix_fields(db_path string, id string, fields []TracklistField, mut values map[string]string) ! {
	mut names := map[string]bool{}
	for field in fields {
		if field.enabled {
			for name in expression_fields(field.template) {
				names[name] = true
			}
		}
	}
	if names.len == 0 {
		return
	}
	result := run_query(db_path, 'SELECT ${names.keys().join(', ')} FROM mixes WHERE ${equals('mix_id', id)}')!
	if result.rows.len == 0 {
		return error('there is no mix ${id}')
	}
	for i, name in names.keys() {
		values[name] = result.rows[0][i].text
	}
}

// check_template_names is an error for the value of a setting that has a
// variable that a tracklist doesn't have. Its expressions are checked by running
// them (see update_settings).
fn check_template_names(template string) ! {
	known := tracklist_variables.map(it.name)
	for name in template_names(template) {
		if name !in known {
			return error('\${${name}} is not a variable of a tracklist, they are: ${known.map('\${' +
				it + '}').join(', ')}')
		}
	}
}

// render_template is the value of a setting with each variable replaced by what
// it is, and each expression by what it is with the variables, and the fields of
// the mix that it has (see add_mix_fields), as columns of a row (NULL is
// nothing), without spaces at the start and the end. A field of the mix that
// values doesn't have is empty (or 0). A variable
// that isn't one stays as it is. The values are never part of the SQL, so they
// can have anything in them. The expressions are run in the database (db_path),
// so they can use its functions (such as one made with CREATE FUNCTION), or in
// an empty one without it.
fn render_template(template string, values map[string]string, db_path string) !string {
	parts := template_parts(template)
	expressions := parts.filter(it.expression != '')
	mut results := []string{}
	if expressions.len > 0 {
		mut columns := tracklist_variables.map(it.name)
		mut literals := columns.map(sql_text(values[it] or { '' }))
		for name in expression_fields(template) {
			columns << name
			literals << mix_literal(name, values[name] or { '' })
		}
		mut list := []string{}
		for i, e in expressions {
			list << '(${e.expression}) AS "E${i}"'
		}
		query := 'SELECT ${list.join(', ')} FROM (VALUES ROW(${literals.join(', ')})) AS t (${columns.join(', ')})'
		mut db := open_vsql(if db_path == '' { ':memory:' } else { db_path })!
		defer {
			db.close()
		}
		result := db.query(query) or {
			// What is wrong, without where vsql has the columns.
			msg := without_schema(err.msg()).to_lower()
			return error('${expressions.map('\${{ ' + it.expression + ' }}').join(' ')}: ${msg}')
		}
		for r in result {
			for i in 0 .. expressions.len {
				results << cell_text(r.get('E${i}')!)
			}
		}
	}

	mut text := ''
	mut next := 0
	for part in parts {
		if part.expression != '' {
			text += results[next] or { '' }
			next++
		} else if part.variable != '' {
			text += values[part.variable] or { '\${${part.variable}}' }
		} else {
			text += part.text
		}
	}

	return text.trim_space()
}

// without_schema is an error of vsql without the catalog and schema that it
// names columns with, such as "db".PUBLIC. of "db".PUBLIC.IMPORT_NAME.
fn without_schema(msg string) string {
	mut text := msg
	for {
		i := text.index('".PUBLIC.') or { break }
		start := text[..i].last_index('"') or { break }
		text = text[..start] + text[i + 9..]
	}

	return text
}

// tracklist_sets are what a tracklist sets of a mix: the fields that are
// enabled. A field whose value is only from the tracklist, which doesn't have
// any of it (such as a tracklist without a genre), isn't set.
fn tracklist_sets(fields []TracklistField, values map[string]string, db_path string) ![]SetArg {
	mut sets := []SetArg{}
	for field in fields {
		if !field.enabled {
			continue
		}
		value := render_template(field.template, values, db_path) or {
			return error('${field.field}: ${err.msg()}')
		}
		if value == '' && has_values(field.template) {
			continue
		}
		sets << SetArg{field.field, value}
	}

	return sets
}

// print_settings prints each setting as the argument of "turnip settings"
// that sets it to what it is, so that it can be copied.
fn print_settings(settings []Setting) {
	for setting in settings {
		println(setting_arg(setting.name, setting.value))
	}
}

// setting_arg is the argument that sets a setting, as it's typed in a shell.
fn setting_arg(name string, value string) string {
	return '-set-${name.replace('_', '-')}=${shell_quote(value)}'
}

// settings_command is the arguments of turnip that set settings.
fn settings_command(db_path string, sets []SetArg) []string {
	mut command := ['settings']
	if db_path != default_db_path {
		command << ['--db', db_path]
	}
	for set in sets {
		command << '-set-${set.field.replace('_', '-')}=${set.value}'
	}

	return command
}

// source_aliases_setting is the sources of 1001Tracklists that are another
// name, one per line as "<source> = <name>", where the source is a regular
// expression that the whole of a source has to match, whatever its case, such
// as "(Noisia's )?Vision Radio( .*)? = Vision Radio". A tracklist whose source
// one matches has the name as its import_source (see aliased_source).
const source_aliases_setting = tracklists_prefix + 'source_aliases'

// SourceAlias is a line of the setting of source aliases (see
// source_aliases_setting).
struct SourceAlias {
	pattern string
	name    string
}

// parse_source_aliases are the lines of the setting of source aliases (see
// source_aliases_setting), in their order. A line is split at the first " = ".
// It's an error for a line that isn't an alias, or a source that isn't a
// regular expression.
fn parse_source_aliases(text string) ![]SourceAlias {
	mut aliases := []SourceAlias{}
	for line in text.split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		pattern := line.all_before(' = ').trim_space()
		name := line.all_after(' = ').trim_space()
		if !line.contains(' = ') || pattern == '' || name == '' {
			return error('"${line.trim_space()}" is not a source alias, which is: <source> = <name>')
		}
		regex.regex_opt('^${pattern}$') or {
			return error('"${pattern}" is not a regular expression: ${err.msg()}')
		}
		aliases << SourceAlias{pattern, name}
	}

	return aliases
}

// aliased_source is the name of the first alias whose regular expression the
// whole of a source matches, whatever its case (see source_aliases_setting),
// which is the source when there is none.
fn aliased_source(aliases []SourceAlias, source string) string {
	for alias in aliases {
		mut re := regex.regex_opt('^${alias.pattern}$') or { continue }
		re.flag |= regex.f_ci
		if re.matches_string(source.trim_space()) {
			return alias.name
		}
	}

	return source
}

// aliased_name is the name of a tracklist with the first place that it has its
// source (whatever its case) replaced by the alias of the source (see
// aliased_source), such as "Vision Radio S06E38" of "Noisia's Vision Radio
// S06E38". A name without its source, or a source without an alias, is as it
// is.
fn aliased_name(name string, source string, alias string) string {
	from := source.trim_space()
	if from == '' || alias == from {
		return name
	}
	i := name.to_lower().index(from.to_lower()) or { return name }

	return name[..i] + alias + name[i + from.len..]
}

// ignore_labels_setting is the names of labels (one per line, without their
// case) that are never a label of a track, wherever they are (see
// LabelRules). comment_labels_setting is regular expressions (one per line)
// of what is in the square brackets of a track that is its comment rather
// than a label, such as an episode number like "#12" (which the whole of a
// label has to match).
const ignore_labels_setting = 'ignore_labels'
const comment_labels_setting = 'comment_labels'
const default_comment_labels = r'#\d+'

// default_query_prefix is the start of the names of the settings of the query
// that a new view of each kind has (see default_query_setting).
const default_query_prefix = 'default_query_'

// default_query_setting is the setting of the query that a new view of a kind
// has, which is a whole SELECT (see Kind.app_query for what it is at first). It
// is also the query that an expression is the condition of (see
// view_query_for), such as from a link that opens a new view.
fn default_query_setting(kind_name string) string {
	return default_query_prefix + kind_name
}

// default_view_query is the query that a new view of a kind has (see
// default_query_setting).
fn default_view_query(mut db Db, kind Kind) !string {
	for row in db.query('SELECT setting FROM settings WHERE name = ${sql_text(default_query_setting(kind.name))}')! {
		return row.get_string('SETTING')!
	}

	return kind.app_query()
}

// view_query_for is the query of a view of a kind for what is given, which is
// always a whole SELECT: what is given if it's a SELECT (or WITH), and
// otherwise the default query of the kind (see default_query_setting) with what
// is given as an expression that is its condition (see with_condition).
// Nothing is the default query.
fn view_query_for(db_path string, kind Kind, given string) !string {
	check_given(given)!
	if is_select(given) {
		return given.trim_space()
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	return query_for(default_view_query(mut db, kind)!, given)
}

// genre_tags_setting is how the genres of a mix are written to its file (see
// genre_tags_options). Whatever it is, the database has all of them.
const genre_tags_setting = 'genre_tags'

const default_genre_tags = 'multiple'

// GenreTagsOption is a way to write the genres of a mix to its file, with what
// the settings page calls it.
struct GenreTagsOption {
	value string
	label string
}

// genre_tags_options are the ways to write the genres of a mix to its file:
//
// - none doesn't write them, so the database has them.
// - multiple writes each as a value of its own (see id3_genre_text).
// - comma and slash write one value with them between ", " or " / ", which a
//   sync splits again (see synced_genre).
// - first only writes the first, so the database has the rest.
const genre_tags_options = [
	GenreTagsOption{'none', 'Do not update'},
	GenreTagsOption{'multiple', 'Save multiple genres'},
	GenreTagsOption{'comma', 'Comma separated (, )'},
	GenreTagsOption{'slash', 'Slash separated ( / )'},
	GenreTagsOption{'first', 'Use first genre'},
]

// genre_tags is what genre_tags_setting is.
fn genre_tags(mut db Db) !string {
	for row in db.query("SELECT setting FROM settings WHERE name = '${genre_tags_setting}'")! {
		return row.get_string('SETTING')!
	}

	return default_genre_tags
}

// genre_file_value is what the genres of a mix are written to its file as (see
// genre_tags_options): a value for genre_text, or none when the file isn't
// written (or for multiple, which genre is for).
fn genre_file_value(mode string, genres string) ?string {
	list := split_genres(genres)
	return match mode {
		'comma' { list.join(', ') }
		'slash' { list.join(' / ') }
		'first' {
			if list.len > 0 { list[0] } else { '' }
		}
		else { none }
	}
}

// is_db_genre is if the database has the genres of the mixes that their files
// don't (see genre_tags_options), so a sync keeps them (see synced_genre).
fn is_db_genre(mode string) bool {
	return mode in ['none', 'first']
}

// synced_genre is the genres of a mix after a sync, from what its file has
// (see probe_genre) and what the database had (if the mix is in it). A genre of
// the file is split at ", " and " / " (with the spaces, so that a genre such as
// "Mixes/A State of Trance" stays one), whatever the setting is. The database
// keeps its own when it has what the file doesn't (see is_db_genre): always for
// none, and for first unless the file has another genre than the first of
// them, as it was changed by something else.
fn synced_genre(mode string, file_genre string, db_genre ?string) string {
	genre := join_genres(split_genres(file_genre).map(it.split(' / ').join('\n')))
	if had := db_genre {
		match mode {
			'none' {
				return had
			}
			'first' {
				first := split_genres(had)
				file_first := split_genres(genre)
				if (first.len == 0 && file_first.len == 0)
					|| (first.len > 0 && file_first.len == 1 && file_first[0].to_lower() == first[0].to_lower()) {
					return had
				}
			}
			else {}
		}
	}

	return genre
}

// LabelRules are what the settings say of labels (see ignore_labels_setting).
struct LabelRules {
	ignored  map[string]bool
	comments []string
	// uncommented are the comments that were taken out of the setting, so
	// that the parts of comments that they are are labels again (see
	// find_label_cleanup).
	uncommented []string
}

// with_uncommented is the rules with the comments that before had that they
// don't (see LabelRules.uncommented).
fn (rules LabelRules) with_uncommented(before LabelRules) LabelRules {
	return LabelRules{
		...rules
		uncommented: before.comments.filter(it !in rules.comments)
	}
}

// label_rules are the settings of labels.
fn label_rules(mut db Db) !LabelRules {
	mut values := {
		ignore_labels_setting:  ''
		comment_labels_setting: default_comment_labels
	}
	for row in db.query("SELECT name, setting FROM settings WHERE name IN ('${ignore_labels_setting}', '${comment_labels_setting}')")! {
		values[row.get_string('NAME')!] = row.get_string('SETTING')!
	}

	return label_rules_of(values)
}

// label_rules_of are the rules of labels that the values of their settings
// say (see ignore_labels_setting).
fn label_rules_of(values map[string]string) LabelRules {
	mut ignored := map[string]bool{}
	for line in (values[ignore_labels_setting] or { '' }).split_into_lines() {
		if line.trim_space() != '' {
			ignored[line.trim_space().to_lower()] = true
		}
	}

	return LabelRules{
		ignored:  ignored
		comments: (values[comment_labels_setting] or { default_comment_labels }).split_into_lines().map(it.trim_space()).filter(it != '')
	}
}

// is_comment is if a label is a comment (see comment_labels_setting), whatever
// its case.
fn (rules LabelRules) is_comment(label string) bool {
	return matches_any(rules.comments, label)
}

// was_comment is if a part of a comment was a label that was a comment by a
// rule that was taken out (see LabelRules.uncommented), whatever its case.
fn (rules LabelRules) was_comment(part string) bool {
	return matches_any(rules.uncommented, part)
}

// matches_any is if all of text matches any of the regular expressions,
// whatever its case.
fn matches_any(patterns []string, label string) bool {
	for pattern in patterns {
		mut re := regex.regex_opt('^${pattern}$') or { continue }
		// Without the case, such as "EP" and "ep".
		re.flag |= regex.f_ci
		if re.matches_string(label.trim_space()) {
			return true
		}
	}

	return false
}

// is_label is if a label can be one of a track: it's not ignored and not a
// comment.
fn (rules LabelRules) is_label(label string) bool {
	return label.trim_space().to_lower() !in rules.ignored && !rules.is_comment(label)
}

// split is the labels of a track (written together, see split_labels) and its
// comment, where the labels that are comments are in the comment instead
// (after what it had, with ", " between them). It's true when any was moved.
fn (rules LabelRules) split(label string, comment string) (string, string, bool) {
	mut labels := []string{}
	mut comments := if comment.trim_space() == '' { []string{} } else { [comment.trim_space()] }
	mut moved := false
	for one in split_labels(label) {
		if rules.is_comment(one) {
			comments << one
			moved = true
		} else {
			labels << one
		}
	}
	if !moved {
		return label, comment, false
	}

	return labels.join(label_separator), comments.join(', '), true
}
