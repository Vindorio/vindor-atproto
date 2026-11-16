%% Crypto and DNS primitives for atproto OAuth (DPoP, PKCE, handle
%% resolution), straight from OTP.
-module(vindor_auth_ffi).
-export([generate_key/0, sign/2, sha256/1, random_bytes/1, txt_records/1,
         seal/2, unseal/2, public_host/1]).

%% A fresh P-256 key pair: {Private, X, Y}, with X and Y 32 bytes each.
generate_key() ->
    {<<4, X:32/binary, Y:32/binary>>, Private} =
        crypto:generate_key(ecdh, prime256v1),
    {Private, X, Y}.

%% ES256: ECDSA P-256 over SHA-256, returned as the 64-byte R || S that JWS
%% wants (OTP produces DER).
sign(Message, Private) ->
    Der = crypto:sign(ecdsa, sha256, Message, [Private, prime256v1]),
    {'ECDSA-Sig-Value', R, S} = public_key:der_decode('ECDSA-Sig-Value', Der),
    <<R:256/big-unsigned, S:256/big-unsigned>>.

sha256(Data) -> crypto:hash(sha256, Data).

random_bytes(N) -> crypto:strong_rand_bytes(N).

%% TXT records for a name, each as one binary.
txt_records(Name) ->
    Records = inet_res:lookup(binary_to_list(Name), in, txt, [{timeout, 3000}]),
    [unicode:characters_to_binary(lists:flatten(Parts)) || Parts <- Records].

%% AES-256-GCM. The result is IV (12 bytes) || tag (16 bytes) || ciphertext.
seal(Key, Plain) ->
    IV = crypto:strong_rand_bytes(12),
    {Cipher, Tag} =
        crypto:crypto_one_time_aead(aes_256_gcm, Key, IV, Plain, <<>>, true),
    <<IV/binary, Tag/binary, Cipher/binary>>.

unseal(Key, <<IV:12/binary, Tag:16/binary, Cipher/binary>>) ->
    case crypto:crypto_one_time_aead(aes_256_gcm, Key, IV, Cipher, <<>>, Tag, false) of
        Plain when is_binary(Plain) -> {ok, Plain};
        _ -> {error, nil}
    end;
unseal(_Key, _Other) ->
    {error, nil}.

%% Does this host name resolve, and only to addresses on the public
%% internet? Used before fetching a URL that came from a visitor.
public_host(Host) ->
    Name = binary_to_list(Host),
    Addresses = addresses(Name, inet) ++ addresses(Name, inet6),
    Addresses =/= [] andalso lists:all(fun public_address/1, Addresses).

addresses(Name, Family) ->
    case inet:getaddrs(Name, Family) of
        {ok, Found} -> Found;
        _ -> []
    end.

public_address({0, _, _, _}) -> false;
public_address({10, _, _, _}) -> false;
public_address({100, B, _, _}) when B >= 64, B =< 127 -> false;
public_address({127, _, _, _}) -> false;
public_address({169, 254, _, _}) -> false;
public_address({172, B, _, _}) when B >= 16, B =< 31 -> false;
public_address({192, 0, 0, _}) -> false;
public_address({192, 168, _, _}) -> false;
public_address({198, B, _, _}) when B =:= 18; B =:= 19 -> false;
public_address({A, _, _, _}) when A >= 224 -> false;
public_address({_, _, _, _}) -> true;
%% :: and ::1
public_address({0, 0, 0, 0, 0, 0, 0, _}) -> false;
%% IPv4 written as IPv6 (::ffff:a.b.c.d and 64:ff9b::a.b.c.d)
public_address({0, 0, 0, 0, 0, 16#ffff, H, L}) -> public_address(v4(H, L));
public_address({16#64, 16#ff9b, 0, 0, 0, 0, H, L}) -> public_address(v4(H, L));
%% fc00::/7 private, fe80::/10 link-local, ff00::/8 multicast
public_address({A, _, _, _, _, _, _, _}) when A band 16#fe00 =:= 16#fc00 -> false;
public_address({A, _, _, _, _, _, _, _}) when A band 16#ffc0 =:= 16#fe80 -> false;
public_address({A, _, _, _, _, _, _, _}) when A band 16#ff00 =:= 16#ff00 -> false;
public_address({_, _, _, _, _, _, _, _}) -> true.

v4(H, L) -> {H bsr 8, H band 255, L bsr 8, L band 255}.
