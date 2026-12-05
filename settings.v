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
	'grouping':     '\${import_grouping}'
	'artist':       '\${import_artist}'
	'album_artist': '\${import_artist}'
	'title':        '\${import_name}'
	'album':        '\${import_date} \${import_name}'
	'date':         '\${import_year}'
	'genre':        '\${import_genre}'
	'comment':      '\${import_short_link}'
	'cover':        '\${import_artwork}'
	'name':         '\${import_name}'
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
// (such as import_grouping for mix_grouping), or what the page has (such as
// import_url).
const tracklist_variables = [
	TracklistVariable{'import_artist', 'The artist, from the title of the tracklist.', 'Sound Quelle'},
	TracklistVariable{'import_name', 'The name of the mix: the title of the tracklist without the artist, the location and the date. It usually has the source, the episode and a subtitle. It is what is before the date if the title is not "<artist> - <name> <date>" (or with @), and the whole title without a date.', 'Colorcast 291'},
	TracklistVariable{'import_episode', 'The episode, which is the number at the end of the name (or after "Episode", "Ep." or "#"). A number that looks like a year (such as "Ibiza 2026") is not one, unless it is said to be an episode. What is before the first comma is first, as what is after it is a subtitle.', '291'},
	TracklistVariable{'import_location', 'Where a set at an event was played, which is what is after the @ of "<artist> - <name> @ <location> <date>", or after the first comma (not in brackets) of "<artist> @ <name>, <location> <date>". If the title ends with brackets that have a comma in them, it is what is in them without a date. It is empty for any other title.', 'Ziggo Dome Amsterdam, Netherlands'},
	TracklistVariable{'import_date', 'The date, from the title.', '2026-10-15'},
	TracklistVariable{'import_year', 'The year of the date.', '2026'},
	TracklistVariable{'import_grouping', 'The first source, which is the radio show or the event.', 'Colorcast'},
	TracklistVariable{'import_genre', 'The styles of music.', 'Trance, Progressive'},
	TracklistVariable{'import_track_count', 'How many tracks it has.', '17'},
	TracklistVariable{'import_tracklist', 'The tracks, one per line as a tracklist is written (without the time where it has none).', '[01:02:03] 7. Artist - Title (Version) [Label]'},
	TracklistVariable{'import_title', 'The whole title of the tracklist as it is.', 'Sound Quelle - Colorcast 291 2026-10-15'},
	TracklistVariable{'import_url', 'The address of the page of the tracklist.', 'https://www.1001tracklists.com/tracklist/…'},
	TracklistVariable{'import_short_link', 'The short link of the tracklist.', 'https://1001.tl/1u7zqrvk'},
	TracklistVariable{'import_artwork', 'The address of the image of the artwork.', 'https://cdn.1001tracklists.com/images/…'},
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
		Setting{comment_labels_setting, default_comment_labels}]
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
	if is_bool_setting(set.field) {
		return parse_set_bool(SetArg{set.field.replace('_', '-'), set.value})!.str()
	}
	check_template(set.value)!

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

	mut db := open_db(db_path)!
	defer {
		db.close()
	}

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
		set_new_paths(mut db)!
	}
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
// (such as \${import_name}), or an expression of SQL (such as
// \${{ UPPER(import_name) }}), which has the variables as columns.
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

// check_template is an error for the value of a setting that has a variable
// that a tracklist doesn't have, or an expression that can't be run (it's run
// with each variable empty).
fn check_template(template string) ! {
	known := tracklist_variables.map(it.name)
	for name in template_names(template) {
		if name !in known {
			return error('\${${name}} is not a variable of a tracklist, they are: ${known.map('\${' +
				it + '}').join(', ')}')
		}
	}
	render_template(template, map[string]string{})!
}

// render_template is the value of a setting with each variable replaced by what
// it is, and each expression by what it is with the variables as columns of a
// row (NULL is nothing), without spaces at the start and the end. A variable
// that isn't one stays as it is. The values are never part of the SQL, so they
// can have anything in them.
fn render_template(template string, values map[string]string) !string {
	parts := template_parts(template)
	expressions := parts.filter(it.expression != '')
	mut results := []string{}
	if expressions.len > 0 {
		columns := tracklist_variables.map(it.name)
		row := columns.map(sql_text(values[it] or { '' })).join(', ')
		mut list := []string{}
		for i, e in expressions {
			list << '(${e.expression}) AS "E${i}"'
		}
		query := 'SELECT ${list.join(', ')} FROM (VALUES ROW(${row})) AS t (${columns.join(', ')})'
		mut db := vsql.open(':memory:')!
		defer {
			db.close()
		}
		result := db.query(query) or {
			// What is wrong, without where vsql has the columns.
			msg := err.msg().replace('":memory:".PUBLIC.', '').to_lower()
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

// substitute is the value of a setting with each of its variables replaced by
// what it is, without spaces at the start and the end.
fn substitute(template string, values map[string]string) string {
	mut text := template
	for name, value in values {
		text = text.replace('\${${name}}', value)
	}

	return text.trim_space()
}

// tracklist_sets are what a tracklist sets of a mix: the fields that are
// enabled. A field whose value is only from the tracklist, which doesn't have
// any of it (such as a tracklist without a genre), isn't set.
fn tracklist_sets(fields []TracklistField, values map[string]string) ![]SetArg {
	mut sets := []SetArg{}
	for field in fields {
		if !field.enabled {
			continue
		}
		value := render_template(field.template, values) or {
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

// ignore_labels_setting is the names of labels (one per line, without their
// case) that are never a label of a track, wherever they are (see
// LabelRules). comment_labels_setting is regular expressions (one per line)
// of what is in the square brackets of a track that is its comment rather
// than a label, such as an episode number like "#12" (which the whole of a
// label has to match).
const ignore_labels_setting = 'ignore_labels'
const comment_labels_setting = 'comment_labels'
const default_comment_labels = r'#\d+'

// LabelRules are what the settings say of labels (see ignore_labels_setting).
struct LabelRules {
	ignored  map[string]bool
	comments []string
}

// label_rules are the settings of labels.
fn label_rules(mut db vsql.Connection) !LabelRules {
	mut values := {
		ignore_labels_setting:  ''
		comment_labels_setting: default_comment_labels
	}
	for row in db.query("SELECT name, setting FROM settings WHERE name IN ('${ignore_labels_setting}', '${comment_labels_setting}')")! {
		values[row.get_string('NAME')!] = row.get_string('SETTING')!
	}
	mut ignored := map[string]bool{}
	for line in values[ignore_labels_setting].split_into_lines() {
		if line.trim_space() != '' {
			ignored[line.trim_space().to_lower()] = true
		}
	}

	return LabelRules{
		ignored:  ignored
		comments: values[comment_labels_setting].split_into_lines().map(it.trim_space()).filter(it != '')
	}
}

// is_comment is if a label is a comment (see comment_labels_setting), whatever
// its case.
fn (rules LabelRules) is_comment(label string) bool {
	for pattern in rules.comments {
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
