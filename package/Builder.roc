import path.Path
import Base exposing [
	ArgExtractErr,
	ArgParser,
	ArgParserResult,
	ArgParserState,
	OptionConfig,
	ParameterConfig,
	SubcommandConfig,
	SubcommandsConfig,
	help_option,
	map_successfully_parsed,
	on_successful_arg_parse,
	version_option,
]
import Extract
import Parser exposing [ParsedArg]

Builder(data, from_action, to_action) := {
	parser : ArgParser(data),
	options : List(OptionConfig),
	parameters : List(ParameterConfig),
	subcommands : SubcommandsConfig,
}.{
	GetOptionsAction : { get_options : {} }
	GetParamsAction : { get_params : {} }
	StopCollectingAction : []

	CliBuilder(data, from_action, to_action) : Builder(data, from_action, to_action)

	from_arg_parser : (List(ParsedArg) -> Try({ data : data, remaining_args : List(ParsedArg) }, ArgExtractErr)) -> CliBuilder(data, from_action, to_action)
	from_arg_parser = |parser| {
		new_parser = |{ args, subcommand_path }|
			match parser(args) {
				Ok({ data, remaining_args }) =>
					ArgParserResult.SuccessfullyParsed({ data, remaining_args, subcommand_path })

				Err(err) =>
					ArgParserResult.IncorrectUsage(err, { subcommand_path: subcommand_path })
			}

		{
			parser: new_parser,
			options: [],
			parameters: [],
			subcommands: NoSubcommands,
		}
	}

	from_full_parser : ArgParser(data) -> CliBuilder(data, from_action, to_action)
	from_full_parser = |parser| {
		parser,
		options: [],
		parameters: [],
		subcommands: NoSubcommands,
	}

	add_option : CliBuilder(state, from_action, to_action), OptionConfig -> CliBuilder(state, from_action, to_action)
	add_option = |{ parser, options, parameters, subcommands }, new_option| {
		parser,
		options: options.append(new_option),
		parameters,
		subcommands,
	}

	add_parameter : CliBuilder(state, from_action, to_action), ParameterConfig -> CliBuilder(state, from_action, to_action)
	add_parameter = |{ parser, options, parameters, subcommands }, new_parameter| {
		parser,
		options,
		parameters: parameters.append(new_parameter),
		subcommands,
	}

	add_subcommands : CliBuilder(state, from_action, to_action), SubcommandsConfig -> CliBuilder(state, from_action, to_action)
	add_subcommands = |{ parser, options, parameters, subcommands }, new_subcommands| {
		parser,
		options,
		parameters,
		subcommands: merge_subcommands(subcommands, new_subcommands),
	}

	set_parser : CliBuilder(state, from_action, to_action), ArgParser(next_state) -> CliBuilder(next_state, from_action, to_action)
	set_parser = |{ options, parameters, subcommands, parser: _old_parser }, next_parser| {
		options,
		parameters,
		subcommands,
		parser: next_parser,
	}

	update_parser : CliBuilder(state, from_action, to_action), ({ data : state, remaining_args : List(ParsedArg) } -> Try({ data : next_state, remaining_args : List(ParsedArg) }, ArgExtractErr)) -> CliBuilder(next_state, from_action, to_action)
	update_parser = |{ parser, options, parameters, subcommands }, updater| {
		new_parser =
			on_successful_arg_parse(
				parser,
				|{ data, remaining_args, subcommand_path }|
					match updater({ data, remaining_args }) {
						Err(err) => ArgParserResult.IncorrectUsage(err, { subcommand_path: subcommand_path })
						Ok({ data: updated_data, remaining_args: rest_of_args }) =>
							ArgParserResult.SuccessfullyParsed({ data: updated_data, remaining_args: rest_of_args, subcommand_path })
					},
			)

		Builder.set_parser({ parser, options, parameters, subcommands }, new_parser)
	}

	bind_parser : CliBuilder(state, from_action, to_action), (ArgParserState(state) -> ArgParserResult(ArgParserState(next_state))) -> CliBuilder(next_state, from_action, to_action)
	bind_parser = |{ parser, options, parameters, subcommands }, updater| {
		new_parser : ArgParser(next_state)
		new_parser =
			on_successful_arg_parse(
				parser,
				|{ data, remaining_args, subcommand_path }|
					updater({ data, remaining_args, subcommand_path }),
			)

		Builder.set_parser({ parser, options, parameters, subcommands }, new_parser)
	}

	into_parts :
		CliBuilder(state, from_action, to_action) -> {
			parser : ArgParser(state),
			options : List(OptionConfig),
			parameters : List(ParameterConfig),
			subcommands : SubcommandsConfig,
		}
	into_parts = |{ parser, options, parameters, subcommands }| {
		parser,
		options,
		parameters,
		subcommands,
	}

	map : CliBuilder(a, from_action, to_action), (a -> b) -> CliBuilder(b, from_action, to_action)
	map = |{ parser, options, parameters, subcommands }, mapper| {
		combined_parser = |input|
			map_successfully_parsed(
				parser(input),
				|{ data, remaining_args, subcommand_path }|
					{ data: mapper(data), remaining_args, subcommand_path },
			)

		{
			parser: combined_parser,
			options,
			parameters,
			subcommands,
		}
	}

	combine : CliBuilder(a, action1, action2), CliBuilder(b, action2, action3), (a, b -> c) -> CliBuilder(c, action1, action3)
	combine = |{ parser: left_parser, options: left_options, parameters: left_parameters, subcommands: left_subcommands }, { parser: right_parser, options: right_options, parameters: right_parameters, subcommands: right_subcommands }, combiner| {
		# When the right side calls this command's subcommands, the arguments
		# after the subcommand's name belong to that subcommand alone, so the
		# left side only sees the arguments before it. Whatever the left side
		# leaves of those is put back in front of the name for the right side.
		# Only that case keeps a list of this level's options: a closure that
		# held one at every combination would make a CLI of n options keep n
		# lists of up to n options, and copy each of them while it is built.
		split_args =
			match (left_subcommands, right_subcommands) {
				(NoSubcommands, HasSubcommands({ commands, .. })) => {
					level_options = left_options.concat(right_options)
					names = commands.map(|(name, _)| name)

					|args|
						match Extract.find_subcommand_boundary(args, level_options, names) {
							Ok(index) => { own: args.take_first(index), rest: args.drop_first(index) }
							Err(NotFound) => { own: args, rest: [] }
						}
				}

				_other => |args| { own: args, rest: [] }
			}

		combined_parser = |{ args, subcommand_path: input_subcommand_path }| {
			{ own, rest } = split_args(args)

			match left_parser({ args: own, subcommand_path: input_subcommand_path }) {
				ShowVersion => ArgParserResult.ShowVersion
				ShowHelp(sp) => ArgParserResult.ShowHelp(sp)
				IncorrectUsage(arg_extract_err, sp) => ArgParserResult.IncorrectUsage(arg_extract_err, sp)
				SuccessfullyParsed({ data, remaining_args, subcommand_path }) =>
					match right_parser({ args: remaining_args.concat(rest), subcommand_path }) {
						ShowVersion => ArgParserResult.ShowVersion
						ShowHelp(sp) => ArgParserResult.ShowHelp(sp)
						IncorrectUsage(arg_extract_err, sp) => ArgParserResult.IncorrectUsage(arg_extract_err, sp)
						SuccessfullyParsed({ data: data2, remaining_args: rest_of_args, subcommand_path: next_sp }) =>
							ArgParserResult.SuccessfullyParsed({ data: combiner(data, data2), remaining_args: rest_of_args, subcommand_path: next_sp })
					}
			}
		}

		{
			parser: combined_parser,
			options: left_options.concat(right_options),
			parameters: left_parameters.concat(right_parameters),
			subcommands: merge_subcommands(left_subcommands, right_subcommands),
		}
	}

	flag_was_passed : OptionConfig, List(ParsedArg) -> Bool
	flag_was_passed = |option, args|
		args.any(
			|arg|
				match arg {
					Short(short) => Parser.names_option(short, option.short)
					ShortGroup(sg) => sg.names.any(|n| Parser.names_option(n, option.short))
					Long(long) => Parser.names_option(long.name, option.long)
					Parameter(_) | PassedThrough(_) => False
				},
		)

	check_for_help_and_version : CliBuilder(state, from_action, to_action) -> CliBuilder(state, from_action, to_action)
	check_for_help_and_version = |{ parser, options, parameters, subcommands }| {
		new_parser = |{ args, subcommand_path }|
			match parser({ args, subcommand_path }) {
				ShowHelp(sp) => ArgParserResult.ShowHelp(sp)
				ShowVersion => ArgParserResult.ShowVersion
				other =>
					if Builder.flag_was_passed(help_option, args) {
						ArgParserResult.ShowHelp({ subcommand_path: subcommand_path })
					} else if Builder.flag_was_passed(version_option, args) {
						ArgParserResult.ShowVersion
					} else {
						other
					}
			}

		{
			options: options.concat([help_option, version_option]),
			parameters,
			subcommands,
			parser: new_parser,
		}
	}
}

merge_subcommands : SubcommandsConfig, SubcommandsConfig -> SubcommandsConfig
merge_subcommands = |left, right|
	match (left, right) {
		(NoSubcommands, other) => other
		(other, NoSubcommands) => other
		(HasSubcommands(left_group), HasSubcommands(right_group)) =>
			HasSubcommands({
				commands: left_group.commands.concat(right_group.commands),
				required: left_group.required or right_group.required,
			})
	}

## Mapping a builder transforms parsed data without consuming extra arguments.
expect {
	{ parser, .. } =
		Builder.into_parts(
			Builder.map(
				Builder.from_arg_parser(|args| Ok({ data: args.len(), remaining_args: [] })),
				|value| Count(value),
			),
		)

	out = parser({ args: [Parameter(Path.utf8("123"))], subcommand_path: [] })

	out
		== ArgParserResult.SuccessfullyParsed({
			data: Count(1),
			remaining_args: [],
			subcommand_path: [],
		})
}

## Raw parameter text does not trigger the built-in help flag.
expect {
	args = [Parameter(Path.utf8("-h"))]

	!(Builder.flag_was_passed(help_option, args))
}

## The short help option triggers the built-in help flag.
expect {
	args = [Short("h")]

	Builder.flag_was_passed(help_option, args)
}

## The long help option triggers the built-in help flag.
expect {
	args = [Long({ name: "help", value: Err(NoValue) })]

	Builder.flag_was_passed(help_option, args)
}

## A value attached to the long help option still triggers help handling.
expect {
	args = [Long({ name: "help", value: Ok(Path.utf8("123")) })]

	Builder.flag_was_passed(help_option, args)
}
