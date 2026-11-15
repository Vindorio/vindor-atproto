%% Thin FFI over brod (Kafka client for the BEAM), used against Apache Kafka.
%% Everything returned to Gleam is a plain tuple or binary; errors are
%% stringified so the Gleam side stays simple.
-module(vindor_brod_ffi).
-export([connect/3, produce/4, partitions/2, fetch/4]).

connect(Host, Port, ClientId) ->
    case application:ensure_all_started(brod) of
        {ok, _} ->
            Id = binary_to_atom(ClientId, utf8),
            Endpoints = [{binary_to_list(Host), Port}],
            Config = [{auto_start_producers, true},
                      {default_producer_config, [{required_acks, -1}]}],
            case brod:start_client(Endpoints, Id, Config) of
                ok -> {ok, Id};
                {error, {already_started, _}} -> {ok, Id};
                {error, Reason} -> {error, fmt(Reason)}
            end;
        {error, Reason} -> {error, fmt(Reason)}
    end.

%% Partition by key hash so every event for one record id stays ordered.
produce(Client, Topic, Key, Value) ->
    case brod:produce_sync(Client, Topic, hash, Key, Value) of
        ok -> {ok, nil};
        {error, Reason} -> {error, fmt(Reason)}
    end.

partitions(Client, Topic) ->
    case brod:get_partitions_count(Client, Topic) of
        {ok, N} -> {ok, N};
        {error, Reason} -> {error, fmt(Reason)}
    end.

%% Returns {HighWatermark, [{Offset, Key, Value}]}.
fetch(Client, Topic, Partition, Offset) ->
    Opts = #{max_wait_time => 1000, min_bytes => 1, max_bytes => 1 bsl 20},
    case brod:fetch(Client, Topic, Partition, Offset, Opts) of
        {ok, {Hw, Messages}} ->
            {ok, {Hw, [{O, bin(K), bin(V)} ||
                          {kafka_message, O, K, V, _TsType, _Ts, _Headers} <- Messages]}};
        {error, Reason} -> {error, fmt(Reason)}
    end.

bin(undefined) -> <<>>;
bin(B) when is_binary(B) -> B.

fmt(Term) -> unicode:characters_to_binary(io_lib:format("~p", [Term])).
