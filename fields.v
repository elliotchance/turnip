module main

import elliotchance.vsql.vsql

// The fields table is the registry of every field: what it's of, how it's
// shown, if it can be set (and by which argument) and where it is in an audio
// file. It's written from the kinds (see kinds.v), which is where a field is
// added or changed, so that the help of the commands, the app and anything else
// that reads the database all have the same.

// fields_table has a row for each field of each kind. table_name is the table
// that it's a column of (the kind) and column_name is the column. cli_name is
// the argument that sets it (such as "-set-title"), or empty for one that can't
// be set, which is what updatable says. type is how it's shown and what it can
// be (see FieldKind.type_name), not the type of the column. id3_tag is the
// frame of an ID3v2 tag that it's read from and written to, or empty for one
// that isn't of the audio file.
//
// group_name and order_number are where the field is where the one that has it
// is edited in the app: the fields of a group are together under its name, in
// the order of their numbers, and the groups are in the order of their first
// field. They are nothing to a command.
const fields_table = "CREATE TABLE fields (
	table_name VARCHAR NOT NULL,
	column_name VARCHAR NOT NULL,
	cli_name VARCHAR DEFAULT '' NOT NULL,
	type VARCHAR NOT NULL,
	updatable BOOLEAN NOT NULL,
	id3_tag VARCHAR DEFAULT '' NOT NULL,
	description VARCHAR NOT NULL,
	group_name VARCHAR NOT NULL,
	order_number INTEGER NOT NULL,
	PRIMARY KEY (table_name, column_name)
)"

// FieldRow is a row of the fields table.
struct FieldRow {
	table_name  string
	column_name string
	// cli_name and id3_tag are empty for a field that has none.
	cli_name    string
	type_name   string
	updatable   bool
	id3_tag     string
	description string
	// group_name and order_number are for the app, see fields_table.
	group_name   string
	order_number int
}

// id3_tags are the frames of the fields that are not a text frame of their own
// (see id3_text_fields). The grouping is also read from TIT1, and the date from
// TYER and TDAT in ID3v2.3.
const id3_tags = {
	'grouping':     'GRP1'
	'track_number': 'TRCK'
	'track_total':  'TRCK'
	'disc_number':  'TPOS'
	'disc_total':   'TPOS'
	'date':         'TDRC'
	'comment':      'COMM'
	'cover':        'APIC'
}

// id3_tag_of is the frame of a field of a mix, or empty if it has none.
fn id3_tag_of(field string) string {
	return id3_text_fields[field] or { id3_tags[field] or { '' } }
}

// id3_tag is the frame of a field of the kind, or empty if it has none. The
// name of what has one (such as a grouping) is from a field of the mixes, and an
// artist is from two of them.
fn (k Kind) id3_tag(field string) string {
	if k.name == 'mixes' {
		// Only a field of the file has a tag.
		if !field.starts_with(file_prefix) {
			return ''
		}

		return id3_tag_of(field[file_prefix.len..])
	}
	if field == 'name' && k.name in name_fields {
		return name_fields[k.name].map(id3_tag_of(it)).join(', ')
	}

	return ''
}

// set_name is the argument that sets a field, such as "-set-album-artist".
fn set_name(field string) string {
	return '-set-${field.replace('_', '-')}'
}

// file_group and database_group are the groups of the fields that can be set:
// the ones that are of the audio files and the ones that only the database
// has. The others are in a group that says what they are about.
const file_group = 'Audio file'
const database_group = 'Database only'

// mix_group is the group of the fields of a mix itself, which are only in the
// database: what it was imported as, whatever the tags of its file are.
const mix_group = 'Mix'

// tracklist_group is the group of the tracklist of a mix, which is its cue
// sheet.
const tracklist_group = 'Tracklist'

// cue_group is the group of the other fields that are in cue sheets (see
// cue_fields): of the cue sheet of a mix, or of each that has a track.
const cue_group = 'Cue sheet'

// cue_fields are the fields of a kind that are written to cue sheets (see
// rewrite_cues), other than the tracklist of a mix.
fn (k Kind) cue_fields() []string {
	return match k.name {
		'mixes' { ['urls'] }
		'tracks' { ['labels', 'urls'] }
		else { [] }
	}
}

// registry is the rows of the fields table for a kind, in the order of their
// names.
fn (k Kind) registry() []FieldRow {
	// What can be set is by the name of the field without its prefix (see
	// Kind.short), as the argument that sets it is.
	updatable := k.set_fields()
	// The order in the app: what can be set as the command has it, the tags of
	// the files first, and then the rest as the kind has them.
	mut ordered := []string{}
	for name in updatable {
		if k.id3_tag(name) != '' {
			ordered << name
		}
	}
	for name in updatable {
		if k.id3_tag(name) == '' {
			ordered << name
		}
	}
	for field in k.fields {
		if k.short(field.name) !in updatable {
			ordered << k.short(field.name)
		}
	}

	mut rows := []FieldRow{}
	for field in k.sorted_fields() {
		short := k.short(field.name)
		can_set := k.owns(field.name) && short in updatable
		id3_tag := if k.owns(field.name) { k.id3_tag(short) } else { '' }
		rows << FieldRow{
			table_name:   k.name
			column_name:  field.name
			cli_name:     if can_set { set_name(short) } else { '' }
			type_name:    field.kind.type_name()
			updatable:    can_set
			id3_tag:      id3_tag
			description:  field.description
			group_name:   if !can_set {
				'About the ${k.one}'
			} else if k.name == 'mixes' && short == 'tracklist' {
				tracklist_group
			} else if short in k.cue_fields() {
				if k.name == 'mixes' { cue_group } else { '${cue_group}s' }
			} else if id3_tag != '' {
				if k.name == 'mixes' { file_group } else { '${file_group}s' }
			} else if k.name == 'mixes' {
				mix_group
			} else {
				database_group
			}
			order_number: ordered.index(short) + 1
		}
	}

	return rows
}

// short_name is the name of a field without the prefix of its kind (see
// Kind.short), which is what sets it.
fn (f FieldRow) short_name() string {
	kind := kind_of(f.table_name) or { return f.column_name }

	return kind.short(f.column_name)
}

// field_groups is the fields as they are in the app: the groups in the order
// of their first field, each with its fields in the order of their numbers.
fn field_groups(registry []FieldRow) [][]FieldRow {
	mut fields := registry.clone()
	fields.sort(a.order_number < b.order_number)
	mut names := []string{}
	mut groups := map[string][]FieldRow{}
	for field in fields {
		if field.group_name !in names {
			names << field.group_name
		}
		groups[field.group_name] << field
	}

	return names.map(groups[it])
}

// write_fields makes the fields table what the kinds are. Nothing is written
// if it is that already.
fn write_fields(mut db Db) ! {
	mut wanted := []FieldRow{}
	for kind in kinds {
		wanted << kind.registry()
	}
	if read_fields(mut db, '')! == wanted {
		return
	}

	db.query('DELETE FROM fields')!
	mut insert := db.prepare('INSERT INTO fields (table_name, column_name, cli_name, type, updatable,
		id3_tag, description, group_name, order_number) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)')!
	for row in wanted {
		insert.query({
			'?1': vsql.new_varchar_value(row.table_name)
			'?2': vsql.new_varchar_value(row.column_name)
			'?3': vsql.new_varchar_value(row.cli_name)
			'?4': vsql.new_varchar_value(row.type_name)
			'?5': vsql.new_boolean_value(row.updatable)
			'?6': vsql.new_varchar_value(row.id3_tag)
			'?7': vsql.new_varchar_value(row.description)
			'?8': vsql.new_varchar_value(row.group_name)
			'?9': vsql.new_integer_value(row.order_number)
		})!
	}
}

// read_fields is the rows of the fields table for a table (or for all of them
// without one), in the order of the kinds and then of their names.
fn read_fields(mut db Db, table_name string) ![]FieldRow {
	mut by_table := map[string][]FieldRow{}
	for row in db.query('SELECT table_name, column_name, cli_name, type, updatable, id3_tag,
		description, group_name, order_number FROM fields ORDER BY table_name, column_name')! {
		field := FieldRow{
			table_name:   row.get_string('TABLE_NAME')!
			column_name:  row.get_string('COLUMN_NAME')!
			cli_name:     text_of(row.get('CLI_NAME')!)
			type_name:    row.get_string('TYPE')!
			updatable:    is_loved(row.get('UPDATABLE')!)
			id3_tag:      text_of(row.get('ID3_TAG')!)
			description:  row.get_string('DESCRIPTION')!
			group_name:   row.get_string('GROUP_NAME')!
			order_number: int(row.get('ORDER_NUMBER')!.int_value())
		}
		by_table[field.table_name] << field
	}

	mut rows := []FieldRow{}
	for kind in kinds {
		if table_name == '' || table_name == kind.name {
			rows << by_table[kind.name]
		}
	}

	return rows
}

// find_fields is the fields of a kind from the fields table of a database. If
// there is no database to read (such as for the help of a command before there
// is one) they are the ones that a new database would have.
fn find_fields(db_path string, kind Kind) []FieldRow {
	mut db := open_db(db_path) or { return kind.registry() }
	defer {
		db.close()
	}
	rows := read_fields(mut db, kind.name) or { return kind.registry() }

	return if rows.len == 0 { kind.registry() } else { rows }
}

// print_fields prints the fields of a kind with what they are, and the query
// that its command runs without one.
fn print_fields(kind Kind, fields []FieldRow) {
	// Only the mixes have fields that are of the audio file.
	with_id3 := fields.any(it.id3_tag != '')
	mut rows := [['FIELD', 'TYPE', 'SET']]
	if with_id3 {
		rows[0] << 'ID3'
	}
	rows[0] << 'DESCRIPTION'
	for field in fields {
		mut row := [field.column_name, field.type_name, field.cli_name]
		if with_id3 {
			row << field.id3_tag
		}
		row << field.description
		rows << row
	}
	println('The fields of ${kind.name}:')
	println('')
	print_table(rows, [])
	println('')
	println('Without a query it is:')
	println('')
	for line in kind.cli_query().split('\n') {
		println('  ${line}')
	}
}
