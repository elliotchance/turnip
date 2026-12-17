module main

import os
import time
import elliotchance.vsql.vsql

// The files of mixes are organized by moving them into the root directory (the
// root_dir setting), where each has the path that the file_name setting makes
// from its fields, such as "Armin van Buuren/A State of Trance 1000.mp3".

// root_dir_setting and file_name_setting are the names of the settings of
// organize.
const root_dir_setting = 'root_dir'
const file_name_setting = 'file_name'

// move_globs_setting is the other files in the folder of a mix that are moved
// with it (into the folder that it's moved to), as globs one per line, such as
// "*.jpg". It's empty at first, so nothing else is moved. "*" is every other
// file. A file of another mix, or any cue sheet, is never one of them, and in
// a folder of several mixes only the files named as the mix is are (see
// plan_others).
const move_globs_setting = 'move_globs'

// remove_empty_dirs_setting is if the folders that a move leaves empty are
// removed, and each folder that they are in that that leaves empty, up to
// (and not) the root directory. It's false at first.
const remove_empty_dirs_setting = 'remove_empty_dirs'

// check_move_globs is an error for a move_globs setting that has a glob that
// isn't only of the folder of a mix.
fn check_move_globs(globs string) ! {
	for glob in split_globs(globs) {
		if glob.contains('/') {
			return error('"${glob}" is a glob of the files in the folder of a mix, so it can not have a /')
		}
		if glob in ['.', '..'] {
			return error('"${glob}" is not a glob of files')
		}
	}
}

// split_globs is the globs of a move_globs setting, without empty lines.
fn split_globs(globs string) []string {
	return globs.split_into_lines().map(it.trim_space()).filter(it != '')
}

// default_file_name is where a mix is put in the root directory: in a
// directory of its grouping (such as the radio show) and its year, named by its
// artist and its title. The extension of the file is added.
const default_file_name = '\${file_grouping}/\${mix_year}/\${file_artist} - \${file_title}'

// file_name_variables are the fields of a mix that the file_name setting can
// have in it, by their names in the view (such as mix_artist), which is every
// field of a mix but where it would be moved to (mix_new_path, which is from
// this).
fn file_name_variables() []string {
	return mixes_kind.fields.map(it.name).filter(mixes_kind.owns(it) && it != 'mix_new_path')
}

// template_columns are the fields of a mix that where it goes (see
// organized_path) needs with a template, with its ID, its file and its cue
// sheet. Only these are selected, as the view calculates every field that is,
// for every mix.
fn template_columns(template string) []string {
	mut columns := ['mix_id', 'file_path', 'file_cue_path', 'file_date']
	for name in file_name_variables() {
		if name !in columns && template.contains(name) {
			columns << name
		}
	}
	for i, e in file_name_expressions(template) {
		columns << '(${e}) AS ${expression_column(i)}'
	}

	return columns
}

// file_name_expressions are the expressions of a file_name setting (each
// \${{ ... }}), in their order. They are SQL with the fields of the mix as
// columns, such as \${{ CASE WHEN mix_track_total > 1 THEN mix_track_number END }}.
fn file_name_expressions(template string) []string {
	return template_parts(template).filter(it.expression != '').map(it.expression)
}

// expression_column is what an expression of a file name (by its position) is
// selected as, which is expression_0 and so on in a row (see mix_rows).
fn expression_column(i int) string {
	return 'mix_expression_${i}'
}

// expression_values are the expressions of a file name for a mix that has the
// fields of row (by their names without mix_), which are run in the database
// (db_path) so that they can use its functions. A field that row doesn't have
// is empty (or 0). They are by their names in a row, such as expression_0.
fn expression_values(db_path string, template string, row map[string]string) !map[string]string {
	expressions := file_name_expressions(template)
	if expressions.len == 0 {
		return map[string]string{}
	}
	mut columns := []string{}
	for name in file_name_variables() {
		columns << '${mix_literal(name, row[name.all_after('mix_')] or { '' })} AS ${name}'
	}
	mut list := []string{}
	for i, e in expressions {
		list << '(${e}) AS ${expression_column(i)}'
	}
	query := 'SELECT ${list.join(', ')} FROM (SELECT ${columns.join(', ')} FROM (VALUES ROW(1)) AS t (x)) AS mixes'
	result := run_query(db_path, query) or {
		return error('${expressions.map('\${{ ' + it + ' }}').join(' ')}: ${without_schema(err.msg()).to_lower()}')
	}
	mut values := map[string]string{}
	for cells in result.rows {
		for i, column in result.columns {
			values[mixes_kind.short(column)] = cells[i].text
		}
	}

	return values
}

// mix_literal is the value of a field of a mix as SQL, which is a number for a
// field that is one (0 when it's empty), and text otherwise.
fn mix_literal(name string, value string) string {
	return match mixes_kind.field_kind(name) {
		.number, .duration, .size, .timestamp { '${value.i64()}' }
		.loved, .listened {
			if value in ['true', '1'] { 'TRUE' } else { 'FALSE' }
		}
		else { sql_text(value) }
	}
}

// max_path_part is the most bytes that a part of a path (a directory or the
// name of a file) can have, which leaves room for the extension under the 255
// that file systems allow.
const max_path_part = 200

// check_root_dir is the root directory as it's kept, which has to be absolute
// (or start with ~, which is the home directory). It can be empty, which is
// that it's not set.
fn check_root_dir(dir string) !string {
	if dir == '' {
		return ''
	}
	mut path := dir
	if path == '~' || path.starts_with('~/') {
		path = os.home_dir() + path[1..]
	}
	if !os.is_abs_path(path) {
		return error('the root directory has to be a whole path, such as /Volumes/Music/Mixes, not "${dir}"')
	}

	return os.norm_path(path)
}

// check_file_name is an error for a file_name setting that can't be a path in
// the root directory.
fn check_file_name(template string) ! {
	if template.trim_space() == '' {
		return error('the file name can not be empty, it is such as ${default_file_name}')
	}
	if template.starts_with('/') {
		return error('the file name is in the root directory, so it can not start with /')
	}
	variables := file_name_variables()
	for name in template_names(template) {
		if name !in variables {
			return error('\${${name}} is not a field of a mix that a file name can have, they are: ${variables.map('\${' +
				it + '}').join(', ')}')
		}
	}
}

// path_part is a value of a field as it's put in a path: what a directory or a
// file can't have in its name on some file systems (such as / and :) is a dash.
fn path_part(value string) string {
	mut text := value
	for c in ['/', '\\', ':', '*', '?', '"', '<', '>', '|'] {
		text = text.replace(c, '-')
	}

	return text.runes().map(if it < ` ` { ` ` } else { it }).string()
}

// clean_path_part is a directory or the name of a file without spaces in a
// row, or spaces, dashes and dots at the start and the end (so it isn't
// hidden, or "..", or "Artist - " for a mix without a title). It's cut to
// max_path_part bytes.
fn clean_path_part(part string) string {
	mut text := part.fields().join(' ').trim(' -.')
	if text.len > max_path_part {
		mut runes := text.runes()
		for runes.string().len > max_path_part {
			runes.delete_last()
		}
		text = runes.string().trim(' -.')
	}

	return text
}

// organized_path is where a mix is in the root directory, by the file_name
// setting, with the extension of its file. row is the fields of the mix by
// their names without mix_ (see mix_rows). A directory that has nothing (such
// as the grouping of a mix without one) isn't in it, and a mix whose name has
// nothing keeps the name of its file.
fn organized_path(root_dir string, template string, row map[string]string) string {
	mut values := map[string]string{}
	for name in file_name_variables() {
		values[name] = path_part(row[name.all_after('mix_')] or { '' })
	}
	// (The view has the year, but a row that isn't from it may not.)
	if 'year' !in row {
		values['mix_year'] = mix_year(row['date'] or { row['file_date'] or { '' } })
	}

	path := row['file_path'] or { '' }
	// A / of the template is a directory, but one of a value (or of an
	// expression, such as a division) isn't.
	mut segments := ['']
	mut expression := 0
	for part in template_parts(template) {
		if part.expression != '' {
			segments[segments.len - 1] += path_part(row['expression_${expression}'] or { '' })
			expression++
		} else if part.variable != '' {
			segments[segments.len - 1] += values[part.variable] or { '\${${part.variable}}' }
		} else {
			for i, piece in part.text.split('/') {
				if i > 0 {
					segments << ''
				}
				segments[segments.len - 1] += piece
			}
		}
	}
	mut parts := []string{}
	for segment in segments {
		text := clean_path_part(segment)
		if text != '' {
			parts << text
		}
	}
	if parts.len == 0 || template.ends_with('/') {
		parts << clean_path_part(os.file_name(path).all_before_last('.'))
	}

	return os.join_path(root_dir, ...parts) + os.file_ext(path)
}

// mix_paths is where the file of a mix (by its ID) is now, and where organize
// would move it to if its fields were set to values (by their names without
// mix_, such as "title"), which are what the edit page has checked.
fn mix_paths(db_path string, id string, values map[string]string) !(string, string) {
	o := new_organizer(db_path)!
	rows := o.mix_rows(db_path, 'WHERE mix_id = ${sql_text(id)}', 'id')!
	mut row := (rows[id] or { return error('there is no mix ${id}') }).clone()
	for name, value in values {
		row[name] = value
	}
	// The year is of the date that it would have.
	if 'file_date' in values {
		row.delete('year')
	}
	// The expressions are of the fields that it would have.
	if values.len > 0 && file_name_expressions(o.template).len > 0 {
		for name, value in edited_expressions(db_path, o.template, id, values)! {
			row[name] = value
		}
	}
	path := row['file_path'] or { '' }

	return path, existing_case(organized_path(o.root_dir, o.template, row))
}

// mix_year is the year of the date of a mix, as mix_year is in the view.
fn mix_year(date string) string {
	return if date.len >= 4 && all_digits(date[..4]) { date[..4] } else { '' }
}

// existing_case is a path with the directories (and the file) that already
// exist as they are on the disk. On a file system where the case of a name
// doesn't matter (such as on a Mac), "asot/x.mp3" goes in the directory "ASOT"
// if it exists, and that is where sync finds it.
fn existing_case(path string) string {
	mut dir := path
	mut rest := []string{}
	for !os.exists(dir) {
		parent := os.dir(dir)
		if parent == dir {
			return path
		}
		rest.prepend(os.file_name(dir))
		dir = parent
	}
	if rest.len == 0 {
		// A file can be renamed to only change its case, so the name of
		// the file stays as it is given.
		return os.join_path(os.real_path(os.dir(dir)), os.file_name(path))
	}

	return os.join_path(os.real_path(dir), ...rest)
}

// Move is a file of a mix that organize moves, and its cue sheet, which is
// moved next to it with the same name (cue_to is empty without one).
struct Move {
	from     string
	to       string
	cue_from string
	cue_to   string
	// others are the other files that are moved with it (see
	// move_globs_setting), each into the folder that it goes to.
	others []OtherMove
	// left are the other files that are not moved as something is where they
	// would go, with why.
	left []string
}

// OtherMove is another file that is moved with a mix (see move_globs_setting).
struct OtherMove {
	from string
	to   string
}

// OrganizeStats is what organize did.
struct OrganizeStats {
mut:
	moved     int
	unchanged int
	skipped   int
	failed    int
}

// Organizer is where the files of mixes are moved to, from the settings.
struct Organizer {
	root_dir          string
	template          string
	move_globs        []string
	remove_empty_dirs bool
	// mix_files are the files of every mix and their cue sheets (in lower
	// case), which are never moved as another file of a mix. It's only known
	// when there are move_globs.
	mix_files map[string]bool
	// mix_dirs are the files of the mixes (in lower case) in each folder (in
	// lower case), which is only known when there are move_globs.
	mix_dirs map[string][]string
}

// new_organizer is the settings of organize. It's an error if the root
// directory isn't set, as nothing can be moved.
fn new_organizer(db_path string) !Organizer {
	mut root_dir := ''
	mut template := ''
	mut globs := []string{}
	mut remove_empty := false
	for setting in find_settings(db_path)! {
		match setting.name {
			root_dir_setting { root_dir = setting.value }
			file_name_setting { template = setting.value }
			move_globs_setting { globs = split_globs(setting.value) }
			remove_empty_dirs_setting { remove_empty = setting.value == 'true' }
			else {}
		}
	}
	if root_dir == '' {
		return error('the root directory that the files are moved into is not set, set it with:\n  turnip settings -set-root-dir=/path/to/Mixes')
	}

	mut mix_files := map[string]bool{}
	mut mix_dirs := map[string][]string{}
	if globs.len > 0 {
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		for row in db.query('SELECT path, cue_path FROM mixes_data')! {
			for column in ['PATH', 'CUE_PATH'] {
				file := row.get_string(column)!
				if file != '' {
					mix_files[file.to_lower()] = true
				}
			}
			mix := row.get_string('PATH')!.to_lower()
			mix_dirs[os.dir(mix)] << mix
		}
	}

	return Organizer{
		root_dir:          root_dir
		template:          template
		move_globs:        globs
		remove_empty_dirs: remove_empty
		mix_files:         mix_files
		mix_dirs:          mix_dirs
	}
}

// sync_paths are the paths that sync reads: the ones that it's given, or else
// the root directory, which is an error if it isn't set.
fn sync_paths(db_path string, given []string) ![]string {
	if given.len > 0 {
		return given
	}
	for setting in find_settings(db_path)! {
		if setting.name == root_dir_setting && setting.value != '' {
			return [setting.value]
		}
	}

	return error('there is no path to sync and the root directory is not set. Sync a path, such as:\n  turnip sync ~/Music/Mixes\nor set the root directory, which is synced without a path:\n  turnip settings -set-root-dir=~/Music/Mixes')
}

// mix_rows are the mixes, each as the text of the fields that organizing them
// needs (by their names without mix_, see Kind.short and template_columns), by
// a field (such as id or path).
fn (o Organizer) mix_rows(db_path string, where string, by string) !map[string]map[string]string {
	mut rows := map[string]map[string]string{}
	all := run_query(db_path, 'SELECT ${template_columns(o.template).join(', ')} FROM mixes ${where}')!
	for cells in all.rows {
		mut row := map[string]string{}
		for i, column in all.columns {
			row[mixes_kind.short(column)] = cells[i].text
		}
		rows[row[by]] = row
	}

	return rows
}

// plan is where a mix is moved to, which is an empty move if it's already
// there. taken is
// where the moves before it go (which are added to by it), as two can't go to
// the same place. It's an error for a mix that can't be moved.
fn (o Organizer) plan(row map[string]string, mut taken map[string]bool) !Move {
	from := row['file_path'] or { '' }
	to := existing_case(organized_path(o.root_dir, o.template, row))
	cue_from := row['file_cue_path'] or { '' }
	cue_to := if cue_from == '' { '' } else { existing_case(to.all_before_last('.') + '.cue') }
	if to == from && cue_to == cue_from {
		return Move{}
	}
	for pair in [[to, from], [cue_to, cue_from]] {
		target, source := pair[0], pair[1]
		if target == '' || target == source {
			continue
		}
		if target.to_lower() in taken {
			return error('${target} is where another mix goes')
		}
		if os.exists(target) && !same_file(target, source) {
			return error('${target} already exists')
		}
	}
	if cue_from != '' && cue_to != cue_from {
		// A cue sheet of several files is left where it is, so the mix is.
		cue_files := read_cue(cue_from) or {
			return error('its cue sheet ${cue_from} can not be read: ${err}')
		}
		if cue_files.len != 1 {
			return error('its cue sheet ${cue_from} is of ${cue_files.len} files, not only it')
		}
	}
	taken[to.to_lower()] = true
	if cue_to != '' {
		taken[cue_to.to_lower()] = true
	}
	others, left := o.plan_others(from, to, mut taken)

	return Move{
		from:     from
		to:       to
		cue_from: cue_from
		cue_to:   cue_to
		others:   others
		left:     left
	}
}

// plan_others are the other files that are moved with a mix (see
// move_globs_setting), from the folder that it's in to the folder that it
// goes to, and the ones that are left (with why) as something is where they
// would go. A file that is moved with another mix before it (as it's in taken
// as "from:" and its path) is not moved again.
//
// A folder that has other mixes that stay in it (that aren't moved before it,
// which are in taken as "leaves:" and their paths) only has the files that
// are named as the file of the mix is (such as "Colorcast 291.jpg" of
// "Colorcast 291.mp3") moved with it, as the rest (such as a cover.jpg) are of
// the folder. They go with the last mix that leaves it.
fn (o Organizer) plan_others(from string, to string, mut taken map[string]bool) ([]OtherMove, []string) {
	dir, to_dir := os.dir(from), os.dir(to)
	taken['leaves:${from.to_lower()}'] = true
	if o.move_globs.len == 0 || dir.to_lower() == to_dir.to_lower() {
		return []OtherMove{}, []string{}
	}
	with_others := (o.mix_dirs[dir.to_lower()] or { [] }).any(it != from.to_lower()
		&& 'leaves:${it}' !in taken)
	stem := os.file_name(from).all_before_last('.').to_lower()
	mut files := []string{}
	for glob in o.move_globs {
		for file in os.glob(os.join_path(dir, glob)) or { [] } {
			if file !in files {
				files << file
			}
		}
	}
	files.sort()
	mut others := []OtherMove{}
	mut left := []string{}
	for file in files {
		lower := file.to_lower()
		// A cue sheet is only moved with the mix that it's of, as it's written
		// again for where that is (see move_mix), even one that the database
		// doesn't know (such as of a file that isn't synced).
		if os.is_dir(file) || lower in o.mix_files || lower == from.to_lower()
			|| lower.ends_with('.cue') || 'from:${lower}' in taken
			|| (with_others && !os.file_name(lower).starts_with(stem)) {
			continue
		}
		other_to := os.join_path(to_dir, os.file_name(file))
		if other_to.to_lower() in taken || os.exists(other_to) {
			left << '${os.file_name(file)} is not moved, ${other_to} already exists'
			continue
		}
		taken['from:${lower}'] = true
		taken[other_to.to_lower()] = true
		others << OtherMove{file, other_to}
	}

	return others, left
}

// print_move prints where a file is moved from and to, after what it is (such
// as "[1/3]").
fn print_move(before string, move Move) {
	println(move_lines(before, move))
}

// move_lines are the lines of print_move: where it's moved to is under where
// it's from, starting at the same column, so that where they differ is easy
// to see.
// Each other file that is moved with it (see move_globs_setting) is under
// them, as "+" and its name, and each that is left is as "!" and why.
fn move_lines(before string, move Move) string {
	with_cue := if move.cue_to != '' { ' (with its cue sheet)' } else { '' }
	indent := ' '.repeat(before.len - 2)
	mut lines := ['${before} ${move.from}${with_cue}', '${indent}-> ${move.to}']
	for other in move.others {
		lines << '${indent}+  ${os.file_name(other.from)}'
	}
	for why in move.left {
		lines << '${indent}!  ${why}'
	}

	return lines.join('\n')
}

// OrganizePlan is what organize would do with the mixes that a query lists:
// the moves, why the ones that can't be moved can't be (skipped), and how many
// are already where they go.
struct OrganizePlan {
	organizer Organizer
	total     int
	moves     []Move
	skipped   []string
	unchanged int
	// in_place are the mixes that are already where they go that have a cue
	// sheet, by their paths, which is written again (see organize_plan).
	in_place []string
	// recased are the folders that are on the disk with only the case of
	// their names different to where the mixes go (see is_recased).
	recased []string
	// mixed_case are the folders that the mixes have in more than one case,
	// which are left in the case that they are on the disk.
	mixed_case []string
}

// plan_organize is what organize would do with the mixes that a query (or an
// expression, see Kind.command_query) lists, without moving anything (see
// plan_moves).
fn plan_organize(db_path string, query string) !OrganizePlan {
	organizer := new_organizer(db_path)!
	keys := mixes_kind.find_keys(db_path, [query])!

	return plan_moves(organizer, organizer.mix_rows(db_path, '', 'id')!, keys)
}

// plan_moves is what organize would do with mixes (by their keys in rows).
// Every move is worked out first, so that what would go where something
// already is (or where another one goes) is known.
fn plan_moves(organizer Organizer, rows map[string]map[string]string, keys []string) OrganizePlan {
	mut moves := []Move{}
	mut skipped := []string{}
	mut unchanged := 0
	mut in_place := []string{}
	mut taken := map[string]bool{}
	mut cases := map[string]string{}
	mut mixed := map[string]bool{}
	for key in keys {
		if key !in rows {
			continue
		}
		row := rows[key].clone()
		for dir in organizer.existing_dirs(row) {
			// (Only the name of the folder itself, as the folder that it's in is
			// counted on its own.)
			if dir.to_lower() in cases
				&& os.file_name(cases[dir.to_lower()]) != os.file_name(dir) {
				mixed[dir.to_lower()] = true
			}
			cases[dir.to_lower()] = dir
		}
		move := organizer.plan(row, mut taken) or {
			skipped << '${row['file_path']}: ${err}'
			continue
		}
		if move.to == '' {
			unchanged++
			if (row['file_cue_path'] or { '' }) != '' {
				in_place << row['file_path']
			}
			continue
		}
		moves << move
	}
	// A folder that the mixes have in more than one case is left as it is.
	mut recased := []string{}
	mut mixed_case := []string{}
	for lower, dir in cases {
		if lower in mixed {
			mixed_case << os.real_path(dir)
			continue
		}
		if is_recased(dir) {
			recased << dir
		}
	}
	// A folder is renamed before the folders in it.
	recased.sort_with_compare(fn (a &string, b &string) int {
		return a.count('/') - b.count('/')
	})

	return OrganizePlan{
		organizer:  organizer
		total:      keys.len
		moves:      moves
		skipped:    skipped
		unchanged:  unchanged
		in_place:   in_place
		recased:    recased
		mixed_case: mixed_case
	}
}

// existing_dirs are the folders where a mix goes (by the settings, as they
// have them) that are on the disk, which can have another case on a file
// system where the case of a name doesn't matter (such as on a Mac), so that a
// mix goes in the folder that is already there (see existing_case).
fn (o Organizer) existing_dirs(row map[string]string) []string {
	mut dirs := []string{}
	mut dir := os.dir(organized_path(o.root_dir, o.template, row))
	for dir.len > o.root_dir.len && dir.starts_with(o.root_dir) {
		if os.exists(dir) {
			dirs << dir
		}
		dir = os.dir(dir)
	}

	return dirs
}

// is_recased is if a folder (see existing_dirs) is on the disk with a name
// that is only another case.
fn is_recased(dir string) bool {
	now := os.file_name(os.real_path(dir))

	return now != os.file_name(dir) && now.to_lower() == os.file_name(dir).to_lower()
}

// recase_dir renames a folder (as the settings have it, see existing_dirs) that
// is on the disk with only the case of its name different, and changes the
// paths of the mixes in it in the database. It is how many mixes were in it.
fn recase_dir(db_path string, dir string) !int {
	now := os.real_path(dir)
	to := os.join_path(os.dir(now), os.file_name(dir))
	if now == to {
		return 0
	}
	// (os.rename would put it in itself, as the new name is a directory that
	// exists, so it goes through a name of its own first.)
	between := now + '.turnip-case'
	os.rename(now, between)!
	os.rename(between, to) or {
		os.rename(between, now) or {}
		return err
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut moves := []Move{}
	for row in db.query('SELECT path, cue_path FROM mixes_data')! {
		path := row.get_string('PATH')!
		if !path.starts_with(now + '/') {
			continue
		}
		cue := row.get_string('CUE_PATH')!
		moves << Move{
			from:     path
			to:       to + path[now.len..]
			cue_from: cue
			cue_to:   if cue.starts_with(now + '/') { to + cue[now.len..] } else { cue }
		}
	}
	db.query('START TRANSACTION')!
	for move in moves {
		stat := os.stat(move.to) or {
			db.query('ROLLBACK')!
			unrecase(to, now)
			return err
		}
		update_mix_rows(mut db, move, stat) or {
			db.query('ROLLBACK')!
			unrecase(to, now)
			return err
		}
	}
	db.query('COMMIT')!
	log_file('renamed the folder ${now} to', to, time.Duration(0))

	return moves.len
}

// unrecase puts a folder that recase_dir renamed back.
fn unrecase(to string, now string) {
	os.rename(to, now + '.turnip-case') or { return }
	os.rename(now + '.turnip-case', now) or {}
}

// organize moves the files of the mixes that a query lists (with their cue
// sheets) to where the settings say, and changes their paths in the database.
// A dry run only shows what would be moved. Where it isn't run in a terminal
// (such as by the app) it also prints its progress (see Progress), as a
// terminal has the moves.
fn organize(db_path string, query string, dry_run bool) !OrganizeStats {
	return organize_plan(db_path, plan_organize(db_path, query)!, dry_run)
}

// organize_files is organize of the mixes of files (by their paths), such as
// the ones that a sync added or updated.
fn organize_files(db_path string, paths []string, dry_run bool) !OrganizeStats {
	organizer := new_organizer(db_path)!

	return organize_plan(db_path, plan_moves(organizer, organizer.mix_rows(db_path, '', 'file_path')!,
		paths), dry_run)
}

// organize_plan does what a plan says (see organize).
fn organize_plan(db_path string, plan OrganizePlan, dry_run bool) !OrganizeStats {
	moves := plan.moves
	mut stats := OrganizeStats{
		unchanged: plan.unchanged
		skipped:   plan.skipped.len
	}

	println('${moves.len} of ${plan.total} ${if plan.total == 1 { 'mix' } else { 'mixes' }} to move into ${plan.organizer.root_dir}')
	for dir in plan.recased {
		println('folder ${os.real_path(dir)}\n     -> ${dir} (only its case)')
	}
	for dir in plan.mixed_case {
		println('folder ${dir} is left as it is, as its mixes have it in more than one case')
	}
	for line in plan.skipped {
		eprintln('skipped ${line}')
	}

	mut progress := &Progress{
		label: 'Moving'
	}
	show_progress := !dry_run && os.is_atty(2) != 1
	for i, move in moves {
		// The numbers are as wide as the last, so every move lines up.
		number := '${i + 1}'
		print_move('[${' '.repeat('${moves.len}'.len - number.len)}${number}/${moves.len}]',
			move)
		if dry_run {
			continue
		}
		plan.organizer.move_mix(db_path, move) or {
			eprintln('failed ${move.from}: ${err}')
			stats.failed++
		}
		stats.moved = i + 1 - stats.failed
		if show_progress {
			progress.print(i + 1, moves.len)
		}
	}
	if dry_run {
		return stats
	}
	// What goes with a mix is made right for where it is too, also for the
	// mixes that are already there: their cue sheets are written again as
	// turnip writes them (one that would be the same isn't, see set_mix), and
	// each folder has the cover art of its first mix (see write_cover_files).
	write_cues(db_path, plan.in_place, CueChange{}) or { eprintln('failed: ${err}') }
	// The folders that only have the case of their names changing are renamed
	// last, as the mixes moved into them as they were.
	for dir in plan.recased {
		n := recase_dir(db_path, dir) or {
			eprintln('failed ${os.real_path(dir)}: ${err}')
			continue
		}
		println('renamed the folder ${dir} (only its case), with ${n} ${if n == 1 {
			'mix'
		} else {
			'mixes'
		}}')
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	// Where every mix goes is worked out again, as it's in the case that the
	// folders are on the disk (see existing_case).
	if plan.recased.len > 0 {
		set_new_paths(mut db, none)!
	}
	write_cover_files(mut db, none)!

	return stats
}

// organize_mix moves the file of a mix (by its path) to where the settings say,
// if it isn't there. It's an error if it can't be moved.
fn (o Organizer) organize_mix(db_path string, path string) ! {
	// It's found by its ID, as a path can't be in the text of the SQL (see
	// mix_ids_of_paths).
	mut db := open_db(db_path)!
	ids := mix_ids_of_paths(mut db, [path]) or {
		db.close()
		return err
	}
	db.close()
	id := ids[path] or { return error('there is no mix with the file ${path}') }
	rows := o.mix_rows(db_path, 'WHERE ${equals('mix_id', id)}', 'file_path')!
	if path !in rows {
		return error('there is no mix with the file ${path}')
	}
	mut taken := map[string]bool{}
	move := o.plan(rows[path].clone(), mut taken)!
	if move.to == '' {
		return
	}
	print_move('moved', move)
	o.move_mix(db_path, move)!
}

// move_mix moves the file of a mix and its cue sheet, and changes where they
// are in the database. Nothing is moved if any of it can't be. Then the other
// files that go with it are moved (one that can't be is left, and says so),
// and the folders that it leaves empty are removed if the settings say so.
fn (o Organizer) move_mix(db_path string, move Move) ! {
	os.mkdir_all(os.dir(move.to))!
	move_file(move.from, move.to)!
	if move.cue_to != '' && move.cue_to != move.cue_from {
		move_cue(move.cue_from, move.cue_to, os.file_name(move.to)) or {
			move_file(move.to, move.from) or {}
			return err
		}
	}
	// Where they are now, as the disk has it, which is another case for a
	// directory that a mix before it made.
	now := Move{
		from:     move.from
		to:       os.real_path(move.to)
		cue_from: move.cue_from
		cue_to:   if move.cue_to == '' { '' } else { os.real_path(move.cue_to) }
	}
	update_mix_path(db_path, now) or {
		if move.cue_to != '' && move.cue_to != move.cue_from {
			move_cue(move.cue_to, move.cue_from, os.file_name(move.from)) or {}
		}
		move_file(move.to, move.from) or {}
		return err
	}

	// Its cue sheet is written again where it is now, as turnip writes it (see
	// write_cues). One of several files can't be, so it only has its FILE
	// changed (see move_cue).
	if now.cue_to != '' {
		write_cues(db_path, [now.to], CueChange{}) or {}
	}

	for other in move.others {
		move_file(other.from, other.to) or { eprintln('left ${other.from}: ${err}') }
	}

	// The directories that it was in are removed if that left them empty,
	// but only those in the root directory.
	if o.remove_empty_dirs {
		for dir in [os.dir(move.from), os.dir(move.cue_from)] {
			for removed in remove_empty_dirs(dir, o.root_dir) {
				println('removed the empty directory ${removed}')
			}
		}
	}
}

// move_file moves a file, which can be to another disk. It never replaces a
// file: it's an error if one is already where it goes, which is checked right
// before it's moved (whatever was planned), unless that is the file itself,
// such as a name that is only changing case on a file system where that's the
// same name.
fn move_file(from string, to string) ! {
	if os.exists(to) && !same_file(from, to) {
		return error('${to} already exists, so ${from} was not moved')
	}
	sw := time.new_stopwatch()
	// The file itself is only renamed: its name can be changing only its case
	// or how its accents are written (such as the "ë" of "Rafaël" as one
	// character or two), which is the same name to the file system.
	if same_file(from, to) {
		os.rename(from, to)!
	} else {
		os.mv(from, to, overwrite: false)!
	}
	log_file('moved ${from} to', to, sw.elapsed())
}

// same_file is if two paths are the same file on the disk.
fn same_file(a string, b string) bool {
	x := os.stat(a) or { return false }
	y := os.stat(b) or { return false }

	return x.dev == y.dev && x.inode == y.inode
}

// move_cue moves a cue sheet, and changes the audio file that it is of (its
// FILE) to the name of the file next to it.
fn move_cue(from string, to string, audio_name string) ! {
	text := os.read_file(from)!
	move_file(from, to)!
	write_logged_file('cue', to, cue_with_file(text, audio_name)) or {
		move_file(to, from) or {}
		return err
	}
}

// cue_with_file is a cue sheet with the name of its audio file changed, and
// everything else as it was.
fn cue_with_file(text string, name string) string {
	mut lines := text.split('\n')
	for i, line in lines {
		trimmed := line.trim_left(' \t﻿')
		if !trimmed.to_upper().starts_with('FILE ') {
			continue
		}
		rest := trimmed[5..].trim_space()
		file_type := if rest.starts_with('"') {
			rest[1..].all_after('"').trim_space()
		} else {
			rest.all_after(' ').trim_space()
		}
		cr := if line.ends_with('\r') { '\r' } else { '' }
		lines[i] = '${line[..line.len - trimmed.len]}FILE "${name}" ${file_type.trim_right('\r')}'.trim_right(' ') +
			cr
	}

	return lines.join('\n')
}

// update_mix_path changes the path of a mix in the database, where it's in the
// mixes, its listens and its tracklist. The file can be another size (or have
// another time) if it was copied to another disk.
fn update_mix_path(db_path string, move Move) ! {
	stat := os.stat(move.to)!
	mut db := open_db(db_path)!
	defer {
		db.close()
	}

	db.query('START TRANSACTION')!
	update_mix_rows(mut db, move, stat) or {
		db.query('ROLLBACK')!
		return err
	}
	db.query('COMMIT')!
}

fn update_mix_rows(mut db Db, move Move, stat os.Stat) ! {
	from := vsql.new_varchar_value(move.from)
	to := vsql.new_varchar_value(move.to)
	mut mix := db.prepare('UPDATE mixes_data SET path = ?, cue_path = ?, size = ?, audio_modified_time = ?, ${modified} WHERE path = ?')!
	mix.query({
		'?1': to
		'?2': vsql.new_varchar_value(move.cue_to)
		'?3': vsql.new_bigint_value(i64(stat.size))
		'?4': vsql.new_bigint_value(stat.mtime)
		'?5': from
	})!
	mut listened := db.prepare('UPDATE listened SET path = ? WHERE path = ?')!
	listened.query({
		'?1': to
		'?2': from
	})!
	mut tracklists := db.prepare('UPDATE tracklists_data SET mix_path = ?, ${modified} WHERE mix_path = ?')!
	tracklists.query({
		'?1': to
		'?2': from
	})!
	mut genres := db.prepare('UPDATE mix_genres SET mix_path = ? WHERE mix_path = ?')!
	genres.query({
		'?1': to
		'?2': from
	})!
}

// remove_empty_dirs removes a directory if it's empty, and then each directory
// that it's in that that leaves empty, up to (and not) the root directory, and
// is the ones that it removed. A directory that isn't in the root directory is
// never removed. One that only has a .DS_Store (which macOS adds) is empty.
fn remove_empty_dirs(dir string, root_dir string) []string {
	mut removed := []string{}
	mut path := dir
	for path.starts_with(root_dir + os.path_separator) && os.is_dir(path) {
		if (os.ls(path) or { break }).any(it != '.DS_Store') {
			break
		}
		os.rm(os.join_path(path, '.DS_Store')) or {}
		os.rmdir(path) or { break }
		removed << path
		path = os.dir(path)
	}

	return removed
}

// edited_expressions are the expressions of a file name for a mix (by its ID)
// with some of its fields (by their names without mix_) set to values, and the
// rest as they are.
fn edited_expressions(db_path string, template string, id string, values map[string]string) !map[string]string {
	mut columns := []string{}
	for name in file_name_variables() {
		if value := values[name.all_after('mix_')] {
			columns << '${mix_literal(name, value)} AS ${name}'
		} else {
			columns << name
		}
	}
	mut list := []string{}
	for i, e in file_name_expressions(template) {
		list << '(${e}) AS ${expression_column(i)}'
	}
	result := run_query(db_path, 'SELECT ${list.join(', ')} FROM (SELECT ${columns.join(', ')} FROM mixes WHERE mix_id = ${sql_text(id)}) AS mixes')!
	mut row := map[string]string{}
	for cells in result.rows {
		for i, column in result.columns {
			row[mixes_kind.short(column)] = cells[i].text
		}
	}

	return row
}
