%% Port assignment for running TCP and TLS Erlang distribution side by side.
%%
%% During the move from `inet_tcp` to `inet_tls` a node can list both in
%% `-proto_dist` (see rel/env.sh.eex). net_kernel then opens one listener per
%% protocol, asks this module for each listener's port in `-proto_dist` order,
%% and dials peers with the last protocol listed. EPMD knows one port per node,
%% so:
%%
%%   - TCP keeps the cluster's fixed port and stays registered in EPMD, which is
%%     how nodes that only speak TCP find it.
%%   - TLS listens on TUIST_CLUSTER_TLS_DISTRIBUTION_PORT and is not registered;
%%     a node that dials with TLS goes straight to that port.
%%
%% Remote commands (no fixed listener) get ephemeral ports for both.
-module(tuist_dist_epmd).

-export([start_link/0, register_node/2, register_node/3,
         listen_port_please/2, port_please/2, port_please/3,
         address_please/3, names/1]).

-define(COUNTER, {?MODULE, listen_calls}).

start_link() ->
    erl_epmd:start_link().

register_node(Name, Port) ->
    register_node(Name, Port, inet).

register_node(Name, Port, Family) ->
    Protocols = protocols(),
    case current_protocol() =:= tls andalso lists:member(tcp, Protocols) of
        %% A negative creation makes net_kernel pick one; the TCP listener's
        %% registration then finds the node name and creation already set.
        true -> {ok, -1};
        false -> erl_epmd:register_node(Name, Port, Family)
    end.

%% net_kernel opens the listeners in `-proto_dist` order and registers each
%% right after opening it, so a counter tells which protocol is asking.
listen_port_please(Name, Host) ->
    Protocol = next_protocol(),
    case application:get_env(kernel, inet_dist_listen_min) of
        {ok, TcpPort} when is_integer(TcpPort), Protocol =:= tls -> {ok, tls_port()};
        {ok, TcpPort} when is_integer(TcpPort) -> {ok, TcpPort};
        _ -> erl_epmd:listen_port_please(Name, Host)
    end.

address_please(Name, Host, Family) ->
    case lists:last(protocols()) of
        tls ->
            case inet:getaddr(Host, Family) of
                {ok, Ip} -> {ok, Ip, tls_port(), 6};
                Error -> Error
            end;
        tcp ->
            erl_epmd:address_please(Name, Host, Family)
    end.

port_please(Name, Ip) ->
    erl_epmd:port_please(Name, Ip).

port_please(Name, Ip, Timeout) ->
    erl_epmd:port_please(Name, Ip, Timeout).

names(Host) ->
    erl_epmd:names(Host).

%% -------------------------------------------------------------------

protocols() ->
    case init:get_argument(proto_dist) of
        {ok, [Protos | _]} -> [protocol(P) || P <- Protos];
        _ -> [tcp]
    end.

protocol(Proto) ->
    case lists:suffix("_tls", Proto) of
        true -> tls;
        false -> tcp
    end.

tls_port() ->
    case os:getenv("TUIST_CLUSTER_TLS_DISTRIBUTION_PORT") of
        false -> 9101;
        Value -> list_to_integer(Value)
    end.

counter() ->
    case persistent_term:get(?COUNTER, undefined) of
        undefined ->
            Ref = counters:new(1, []),
            persistent_term:put(?COUNTER, Ref),
            Ref;
        Ref ->
            Ref
    end.

next_protocol() ->
    counters:add(counter(), 1, 1),
    current_protocol().

current_protocol() ->
    Protocols = protocols(),
    Index = (counters:get(counter(), 1) - 1) rem length(Protocols),
    lists:nth(Index + 1, Protocols).
