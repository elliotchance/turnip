module main

import math
import elliotchance.vsql.vsql
import net.urllib
import os
import time

// The app changes a mix by running the same command that changes it from a
// shell (turnip mixes "mix_id = '...'" -set-...), so that there is only one
// way that a mix is changed.

// edit_fields are the fields that are edited in the app, from the rows of the
// fields table of a kind: the ones that can be set, in the order of their
// numbers. Not a tick, which adds a listen each time that it's set rather than
// being something that is so.
fn edit_fields(registry []FieldRow) []FieldRow {
	mut fields := registry.filter(it.is_edited())
	fields.sort(a.order_number < b.order_number)

	return fields
}

// is_edited is if the field is one that the app has an element of a form for.
// The page of a tracklist isn't, as it's only shown as its size (it's set by
// the bookmark, or turnip import).
fn (f FieldRow) is_edited() bool {
	return f.updatable && f.type_name != 'tick' && f.column_name != 'mix_page_cache'
}

// label is what a field is called where it's edited.
fn (f FieldRow) label() string {
	short := f.short_name()
	if short == 'urls' {
		return 'URLs'
	}

	// A field of the file is not labelled as being it (such as file_title).
	return short.trim_string_left(file_prefix).replace('_', ' ').capitalize()
}

// edit_value is the value that a row (see find_row) has for a field that can
// be set, as it's set.
// Labels and genres are one per line, as addresses are.
fn edit_value(row map[string]string, field FieldRow) string {
	return match field.type_name {
		'heart' { is_true(row[field.column_name]).str() }
		'labels' { split_labels(row[field.column_name]).join('\n') }
		'genres' { split_genres(row[field.column_name]).join('\n') }
		else { row[field.column_name] }
	}
}

// edit_input is the element of a form that sets a field, which is from its
// type. off is for one that is not being set.
fn edit_input(field FieldRow, value string, off bool) string {
	disabled := if off { ' disabled' } else { '' }
	// It's by the name that sets it (see FieldRow.short_name).
	name := esc(field.short_name())

	return match field.type_name {
		'heart' {
			'<select name="${name}"${disabled}>
<option value="true"${if value == 'true' { ' selected' } else { '' }}>true</option>
<option value="false"${if value == 'true' { '' } else { ' selected' }}>false</option>
</select>'
		}
		'textbox' {
			// A tracklist has a line for each track.
			if field.short_name() == 'tracklist' {
				// It's as tall as its lines, so that each is beside the same
				// line of what it is now, and the backdrop under it shows what
				// differs (see edit_js). A browser drops the first line break
				// of a textarea, so one is added for an empty line at the top.
				rows := math.max(value.split_into_lines().len + 1, 8)
				'<div class="lines-edit"><div class="backdrop" aria-hidden="true">${esc(value)}\n</div><textarea name="${name}" rows="${rows}" wrap="off" autocomplete="off" spellcheck="false"${disabled}>\n${esc(value)}</textarea></div>'
			} else {
				'<textarea name="${name}" rows="3" autocomplete="off"${disabled}>${esc(value)}</textarea>'
			}
		}
		'urls', 'labels', 'genres' {
			// One per line.
			rows := math.min(math.max(value.split_into_lines().len + 1, 3), 20)
			placeholder := match field.type_name {
				'urls' { 'One address per line' }
				'genres' { 'One genre per line' }
				else { 'One label per line' }
			}
			'<textarea name="${name}" rows="${rows}" placeholder="${placeholder}" autocomplete="off" spellcheck="false"${disabled}>${esc(value)}</textarea>'
		}
		'date' {
			'<input type="text" name="${name}" value="${esc(value)}" placeholder="YYYY, YYYY-MM or YYYY-MM-DD" autocomplete="off"${disabled}>'
		}
		'cover' {
			// The image that it would be set to is under it (see edit_js).
			'<div class="cover-to"><input type="text" name="${name}" value="${esc(value)}" placeholder="An image (such as a JPEG, a PNG or a WebP): a file, or an address" autocomplete="off" spellcheck="false"${disabled}><img alt="" class="cover" hidden><span class="problem" hidden>It is not an image that can be read.</span></div>'
		}
		else {
			'<input type="text" name="${name}" value="${esc(value)}" autocomplete="off"${disabled}>'
		}
	}
}

// find_row is the one of a kind that has a key (see Kind.key), as the text of
// each of its fields. A field that it doesn't have is empty.
fn find_row(db_path string, kind Kind, key string) !map[string]string {
	result := run_query(db_path, 'SELECT * FROM ${kind.name} WHERE ${kind.key} = ${sql_text(key)}')!
	if result.rows.len == 0 {
		return error('there is no ${kind.one} "${key}"')
	}

	mut row := map[string]string{}
	for i, column in result.columns {
		row[column] = result.rows[0][i].text
	}

	return row
}

// short_row is a row (see find_row) by the names of its fields without the
// prefix of the kind (see Kind.short), such as "title" of a mix. What isn't of
// the kind (such as track_title of a tracklist) is as it is.
fn short_row(kind Kind, row map[string]string) map[string]string {
	mut short := map[string]string{}
	for column, value in row {
		short[kind.short(column)] = value
	}

	return short
}

// EditTarget is what an edit page changes: the one of a kind that has a key,
// or (for a bulk edit) all of what a query lists, which is as the query of the
// command of the kind.
struct EditTarget {
	key   string
	query string
}

// is_bulk is if it's what a query lists.
fn (t EditTarget) is_bulk() bool {
	return t.query.trim_space() != ''
}

// command_query is the query of the command that sets the fields of it.
fn (t EditTarget) command_query(kind Kind) string {
	return if t.is_bulk() { t.query } else { equals(kind.key, t.key) }
}

// find_rows is each of a kind that an edit page changes (see find_row), in the
// order of the query. A bulk edit of nothing is an error, as is a query that
// doesn't select the key, which the command needs too.
fn find_rows(db_path string, kind Kind, target EditTarget) ![]map[string]string {
	if !target.is_bulk() {
		return [find_row(db_path, kind, target.key)!]
	}
	keys := kind.find_keys(db_path, [target.query])!
	if keys.len == 0 {
		return error('the query lists no ${kind.name}')
	}
	all := run_query(db_path, 'SELECT * FROM ${kind.name}')!
	i := all.index(kind.key)
	mut by_key := map[string]map[string]string{}
	for cells in all.rows {
		mut row := map[string]string{}
		for j, column in all.columns {
			row[column] = cells[j].text
		}
		by_key[cells[i].text] = row
	}
	mut rows := []map[string]string{}
	for key in keys {
		if key in by_key {
			rows << by_key[key]
		}
	}

	return rows
}

// common_value is what all of the rows have for a field, which is none if they
// don't all have the same.
fn common_value(rows []map[string]string, field FieldRow) ?string {
	value := edit_value(rows[0], field)
	for row in rows[1..] {
		if edit_value(row, field) != value {
			return none
		}
	}

	return value
}

// count_values is how many different values the rows have for a field.
fn count_values(rows []map[string]string, field FieldRow) int {
	mut seen := map[string]bool{}
	for row in rows {
		seen[edit_value(row, field)] = true
	}

	return seen.len
}

// edit_address is where the one of a kind that has a key is edited. from is
// the page to go back to.
fn edit_address(kind Kind, key string, from string) string {
	return '/edit/${kind.name}?key=${urllib.query_escape(key)}&from=${urllib.query_escape(from)}'
}

// bulk_edit_address is where all of a kind that a query lists are edited.
fn bulk_edit_address(kind Kind, query string, from string) string {
	return '/edit/${kind.name}?q=${urllib.query_escape(where_condition(query))}&from=${urllib.query_escape(from)}'
}

// where_condition is only the condition of the WHERE of a query, which is all
// that a bulk edit needs as the rows are found by it (as an expression of the
// command, see Kind.command_query). A query that has none is "true". What is in
// quotes or parentheses (such as a subquery) is part of it.
fn where_condition(query string) string {
	text := query.trim_space()
	where := clause_words(text, ['where'], 0) or { return 'true' }
	start := where + 'where'.len
	end := clause_words(text, ['group', 'having', 'order', 'limit', 'offset', 'fetch', 'window'],
		start) or { text.len }

	return text[start..end].trim_space()
}

// is_everything is if a bulk query lists all of a kind, as it has no condition.
fn is_everything(query string) bool {
	text := query.trim_space().to_lower()
	return text == '' || text == 'true'
		|| (is_select(text) && clause_words(text, ['where'], 0) == none)
}

// clause_words is where the first of words is in text, from start, as a word of
// the query itself: not in quotes, a name in double quotes, or parentheses.
fn clause_words(text string, words []string, start int) ?int {
	lower := text.to_lower()
	mut depth := 0
	mut quote := u8(0)
	mut i := start
	for i < text.len {
		c := text[i]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == `'` || c == `"` {
			quote = c
		} else if c == `(` {
			depth++
		} else if c == `)` {
			depth--
		} else if depth == 0 && (i == 0 || !is_word_char(text[i - 1])) {
			for word in words {
				end := i + word.len
				if lower[i..].starts_with(word) && (end == text.len || !is_word_char(text[end])) {
					return i
				}
			}
		}
		i++
	}
	return none
}

fn is_word_char(c u8) bool {
	return c.is_letter() || c.is_digit() || c == `_`
}

// set_command is the arguments of turnip that set fields of the one of a kind
// that has a key (see Kind.key).
fn set_command(db_path string, kind Kind, key string, sets []SetArg) []string {
	return edit_command(db_path, kind, EditTarget{ key: key }, sets)
}

// edit_command is the arguments of turnip that set fields of what an edit page
// changes, which also moves the files after with organize.
fn edit_command(db_path string, kind Kind, target EditTarget, sets []SetArg, options SetOptions) []string {
	mut args := [kind.name]
	if db_path != default_db_path {
		args << ['--db', db_path]
	}
	args << target.command_query(kind)
	for set in sets {
		args << '-set-${set.field}=${set.value}'
	}
	if options.organize {
		args << '--organize'
	}

	return args
}

// remove_command is the arguments of turnip that remove what an edit page is
// of (see remove_kind).
fn remove_command(db_path string, kind Kind, target EditTarget) []string {
	mut args := edit_command(db_path, kind, target, [])
	args << '-remove'

	return args
}

// shown_command is the command as it's typed in a shell.
fn shown_command(args []string) string {
	mut words := ['turnip']
	for arg in args {
		// The value of a field is what has the quotes, not the whole argument.
		words << if arg.starts_with('-set-') && arg.contains('=') {
			'${arg.all_before('=')}=${shell_quote(arg.all_after('='))}'
		} else {
			shell_quote(arg)
		}
	}

	return words.join(' ')
}

// shell_quote is a word of a command, in quotes if it has anything that a
// shell would not take as it is. They are double quotes for a word that has a
// single quote (as a query does) and nothing that a shell changes in them. The
// script of the edit page does the same.
fn shell_quote(word string) string {
	if word != '' && word.bytes().all(it.is_alnum() || it in '_@%+=:,./-'.bytes()) {
		return word
	}
	if word.contains("'") && !word.contains_any('"$`\\!') {
		return '"${word}"'
	}

	return "'" + word.replace("'", "'\\''") + "'"
}

// stream_command runs turnip the same as run_turnip, and tells progress each
// line of progress that it prints (see decode_progress) as it prints them. What
// it prints otherwise is its output.
fn stream_command(args []string, progress fn (line ProgressLine)) !string {
	mut p := os.new_process(os.executable())
	defer {
		p.close()
	}
	p.set_args(args)
	p.set_redirect_stdio_merged()
	p.run()

	mut output := ''
	mut pending := ''
	mut finished := false
	for !finished {
		mut chunk := p.pipe_read(.stdout) or { '' }
		if chunk == '' {
			if p.is_alive() {
				time.sleep(20 * time.millisecond)
				continue
			}
			chunk = p.stdout_slurp()
			finished = true
		}
		pending += chunk
		// A terminal has a line of progress that changes (with a "\r"), so
		// that's the end of a line too.
		for {
			i := pending.index_any('\r\n')
			if i < 0 {
				break
			}
			// What clears the rest of a line in a terminal isn't part of it.
			line := pending[..i].replace('\x1b[K', '')
			pending = pending[i + 1..]
			if decoded := decode_progress(line) {
				progress(decoded)
			} else if is_log_line(line) {
				// What -v prints is the log of the app.
				eprintln(line)
			} else if line != '' {
				output += line + '\n'
			}
		}
	}
	output += pending
	p.wait()
	if p.code != 0 {
		return error(output.trim_space())
	}

	return output
}

// run_turnip runs this turnip with arguments, and returns what it printed. It's
// an error with what it printed if it failed.
fn run_turnip(args []string) !string {
	mut command := [os.executable()]
	command << args
	result := os.exec(command)
	output := take_statement_logs(result.output)
	if result.exit_code != 0 {
		return error(output.trim_space())
	}

	return output
}

// tracklist_html is the text of a tracklist with each part of a track in a
// span of its class (tk-start and so on): the time with the number (start), the artist, the
// version with its parentheses, the label without its square brackets and the
// comment with its curly brackets. A line is written as format_track_line
// does, and one that can't be read is as it is. A track whose number is in
// loved ends with #love (tk-love). The numbers are padded as format_tracklist
// does.
fn tracklist_html(text string, loved map[int]bool) string {
	mut lines := []string{}
	mut number := 0
	width := text.split_into_lines().filter(it.trim_space() != '').len.str().len
	padded := has_estimates(text.split_into_lines().map(parse_track_line(it) or { TrackLine{} }))
	for line in text.split_into_lines() {
		if line.trim_space() == '' {
			lines << ''
			continue
		}
		number++
		track := parse_track_line(line) or {
			lines << esc(line)
			continue
		}
		start := format_track_start(track, padded)
		mut artist := escape_track_text(shown_track_name(track.artist))
		if artist.starts_with('[') || (artist.len > 0 && artist[0].is_digit()) {
			artist = '\\' + artist
		}
		mut title := escape_track_text(shown_track_name(track.title))
		if title.len > 0 && title[title.len - 1] in [`)`, `]`, `}`] {
			title = title[..title.len - 1] + '\\' + title[title.len - 1..]
		}
		mut html := '<span class="tk-start">${esc(start)}${pad_number(number, width)}.</span> <span class="tk-artist">${esc(artist)}</span> - ${esc(title)}'
		if track.version.trim_space() != '' {
			html += ' <span class="tk-version">(${esc(escape_brackets(track.version.trim_space(), '()'))})</span>'
		}
		if track.label.trim_space() != '' {
			html += ' [<span class="tk-label">${esc(escape_brackets(track.label.trim_space(), '[]'))}</span>]'
		}
		if track.comment.trim_space() != '' {
			html += ' <span class="tk-comment">{${esc(escape_brackets(track.comment.trim_space(), '{}'))}}</span>'
		}
		if loved[number] {
			html += ' <span class="tk-love">#love</span>'
		}
		lines << html
	}

	return lines.join('\n')
}

// loved_tracks is the numbers of the tracks of the tracklist of a mix that are
// loved.
//
// The path is a parameter, as it can't be in the text of the SQL (see
// mix_ids_of_paths).
fn loved_tracks(db_path string, mix_path string) map[int]bool {
	mut loved := map[int]bool{}
	mut db := open_db(db_path) or { return loved }
	defer {
		db.close()
	}
	mut find := db.prepare('SELECT x.track_number FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id WHERE x.mix_path = ? AND t.loved') or {
		return loved
	}
	rows := find.query({
		'?1': vsql.new_varchar_value(mix_path)
	}) or { return loved }
	for row in rows {
		loved[row.get_int('TRACK_NUMBER') or { 0 }] = true
	}

	return loved
}
