# Erlang on Windows can't use a file with an emoji in its name: it leaves the emoji out, and then
# looks for (or makes!) a file by another name. YouTube titles are full of them.
#
# Windows writes such a character as two halves. Erlang's lowest layer passes halves on fine; it
# only doesn't split the characters itself, or put them back together. Every file operation goes
# through Erlang's module `file`, so this makes a copy of it that does both, from the module that
# comes with the Erlang we build with. Pinchflat.Platform.load_file_module/0 loads it.
#
# Checked against OTP 27.2.4 and its master branch in December 2026. This stops the build when a
# newer version is put together differently.

[destination] = System.argv()

beam = :code.lib_dir(:kernel) |> Path.join("ebin/file.beam") |> File.read!()

{:ok, {:file, [abstract_code: {:raw_abstract_v1, forms}]}} =
  :beam_lib.chunks(beam, [:abstract_code])

# {name, arity} => what's done with its result
wrapped = %{
  {:file_name, 1} => :pf_split,
  {:list_dir, 1} => :pf_join_result,
  {:list_dir_all, 1} => :pf_join_result,
  {:read_link, 1} => :pf_join_result,
  {:read_link_all, 1} => :pf_join_result,
  {:get_cwd, 0} => :pf_join_result,
  {:get_cwd, 1} => :pf_join_result
}

original = fn name -> :"pf_original_#{name}" end

{forms, found} =
  Enum.flat_map_reduce(forms, [], fn
    {:function, line, name, arity, clauses} = form, found ->
      case wrapped[{name, arity}] do
        nil ->
          {[form], found}

        wrapper ->
          args = for n <- 1..arity//1, do: {:var, line, :"A#{n}"}
          call = {:call, line, {:atom, line, original.(name)}, args}
          body = [{:call, line, {:atom, line, wrapper}, [call]}]

          {[
             {:function, line, name, arity, [{:clause, line, args, [], body}]},
             {:function, line, original.(name), arity, clauses}
           ], [{name, arity} | found]}
      end

    # The original's types say nothing about the wrapped versions
    {:attribute, _, :spec, _}, found ->
      {[], found}

    form, found ->
      {[form], found}
  end)

missing = Map.keys(wrapped) -- found
if missing != [], do: raise("Erlang's file module doesn't have #{inspect(missing)} anymore")

helpers = ~S"""
pf_patched() -> true.

pf_split(Name) when is_binary(Name) ->
    case unicode:characters_to_list(Name) of
        Characters when is_list(Characters) ->
            case lists:any(fun(C) -> C > 16#FFFF end, Characters) of
                true -> pf_split(Characters);
                false -> Name
            end;
        _ -> Name
    end;
pf_split([C | Rest]) when is_integer(C), C > 16#FFFF ->
    [16#D800 + ((C - 16#10000) bsr 10), 16#DC00 + ((C - 16#10000) band 16#3FF) | pf_split(Rest)];
pf_split([C | Rest]) -> [C | pf_split(Rest)];
pf_split(Other) -> Other.

pf_join_result({ok, [Name | _] = Names}) when is_list(Name); is_binary(Name) ->
    {ok, [pf_join(N) || N <- Names]};
pf_join_result({ok, Name}) -> {ok, pf_join(Name)};
pf_join_result(Other) -> Other.

pf_join([High, Low | Rest]) when High >= 16#D800, High =< 16#DBFF, Low >= 16#DC00, Low =< 16#DFFF ->
    [16#10000 + ((High - 16#D800) bsl 10) + (Low - 16#DC00) | pf_join(Rest)];
pf_join([C | Rest]) -> [C | pf_join(Rest)];
pf_join(Other) -> Other.
"""

parse = fn parse, text, line, acc ->
  case :erl_scan.tokens([], text, line) do
    {:done, {:ok, tokens, line}, rest} ->
      {:ok, form} = :erl_parse.parse_form(tokens)
      parse.(parse, rest, line, [form | acc])

    _ ->
      Enum.reverse(acc)
  end
end

helper_forms = parse.(parse, String.to_charlist(helpers) ++ ~c"\n", 1, [])

{before_module, [module | rest]} = Enum.split_while(forms, &(not match?({:attribute, _, :module, _}, &1)))
{rest, eof} = Enum.split_while(rest, &(not match?({:eof, _}, &1)))
export = {:attribute, 1, :export, [pf_patched: 0]}
forms = before_module ++ [module, export] ++ rest ++ helper_forms ++ eof

{:ok, :file, patched} = :compile.forms(forms, [:binary, :nowarn_unused_function])

File.mkdir_p!(Path.dirname(destination))
File.write!(destination, patched)
IO.puts("Patched Erlang's file module: #{destination} (#{byte_size(patched)} bytes)")
