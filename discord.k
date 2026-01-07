module discord

import http
import json
import ws

// Discord Channel helper
struct Channel {
    data {
        id: str,
        token: str
    }

    Channel new(channel_id: str, bot_token: str) {
        ret Channel { id: channel_id, token: bot_token };
    }

    bool send_message(content: str) {
        if (this.id.length() == 0 || this.token.length() == 0) {
            print("[channel] error: missing channel_id or token");
            ret false;
        }

        var url = format("https://discord.com/api/v10/channels/{}/messages", this.id);
        var body = format("{\"content\":\"{}\"}", content);
        
        var http = Http.new();
        var headers: str[] = [
            format("Authorization: Bot {}", this.token),
            "Content-Type: application/json"
        ];
        
        var response = http.post_with(url, body, "application/json", headers, 5);
        var status = http.status();
        
        if (status >= 200 && status < 300) {
            http.cleanup();
            ret true;
        } else {
            print("[channel] send_message failed: status={}", status);
            if (response.length() > 0) {
                print("[channel] response: {}", response);
            }
            http.cleanup();
            ret false;
        }
    }
}

// Discord User (author of a message)
struct User {
    data {
        id: str,
        username: str,
        discriminator: str,
        global_name: str,
        avatar: str
    }

    User new() {
        ret User { id: "", username: "", discriminator: "", global_name: "", avatar: "" };
    }
}

// Discord Guild Member info attached to messages
struct Member {
    data {
        nick: str,
        joined_at: str,
        avatar: str,
        mute: bool,
        deaf: bool
    }

    Member new() {
        ret Member { nick: "", joined_at: "", avatar: "", mute: false, deaf: false };
    }
}

// Discord Message from MESSAGE_CREATE events
struct Message {
    data {
        id: str,
        channel_id: str,
        guild_id: str,
        content: str,
        timestamp: str,
        edited_timestamp: str,
        tts: bool,
        pinned: bool,
        msg_type: int,
        author: User,
        member: Member,
        channel: Channel
    }

    Message new() {
        ret Message {
            id: "",
            channel_id: "",
            guild_id: "",
            content: "",
            timestamp: "",
            edited_timestamp: "",
            tts: false,
            pinned: false,
            msg_type: 0,
            author: User.new(),
            member: Member.new(),
            channel: Channel.new("", "")
        };
    }

    void set_token(bot_token: str) {
        this.channel = Channel.new(this.channel_id, bot_token);
    }

    void parse(payload: str) {
        var _json = Json.new(payload);
        
        this.id = _json.get_string("d.id");
        this.channel_id = _json.get_string("d.channel_id");
        this.guild_id = _json.get_string("d.guild_id");
        this.content = _json.get_string("d.content");
        this.timestamp = _json.get_string("d.timestamp");
        this.edited_timestamp = _json.get_string("d.edited_timestamp");
        
        var _tts_s = _json.get("d.tts");
        var _pinned_s = _json.get("d.pinned");
        var _type_s = _json.get("d.type");

        this.tts = (_tts_s == "true");
        this.pinned = (_pinned_s == "true");
        this.msg_type = 0;
        if (_type_s.length() > 0) { this.msg_type = to_int(_type_s); }

        this.author.id = _json.get_string("d.author.id");
        this.author.username = _json.get_string("d.author.username");
        this.author.discriminator = _json.get_string("d.author.discriminator");
        this.author.global_name = _json.get_string("d.author.global_name");
        this.author.avatar = _json.get_string("d.author.avatar");

        this.member.nick = _json.get_string("d.member.nick");
        this.member.joined_at = _json.get_string("d.member.joined_at");
        this.member.avatar = _json.get_string("d.member.avatar");
    }
}

// Minimal Discord Gateway helper using the existing Ws + Json libs.
struct DiscordGateway {
    data {
        ws: Ws,
        token: str,
        session_id: str,
        resume_url: str,
        seq: int,
        heartbeat_interval_ms: int,
        time_since_heartbeat_ms: int,
        identified: bool,
        awaiting_ack: bool,
        zombied: bool
    }

    DiscordGateway new(token: str) {
        var w = Ws.new();
        ret DiscordGateway {
            ws: w,
            token: token,
            session_id: "",
            resume_url: "",
            seq: -1,
            heartbeat_interval_ms: 41250,
            time_since_heartbeat_ms: 0,
            identified: false,
            awaiting_ack: false,
            zombied: false
        };
    }

    bool connect(intents: int) {
        var ok = this.ws.connect("wss://gateway.discord.gg/?v=10&encoding=json");
        if (!ok) {
            print("connect failed: {}", this.ws.last_error());
            ret false;
        }

        var hello = this.ws.recv(10000);
        if (hello.length() == 0) {
            print("no hello frame from gateway");
            ret false;
        }

        var json = Json.new(hello);
        var hb = json.get("d.heartbeat_interval");
        if (hb.length() > 0) {
            this.heartbeat_interval_ms = to_int(hb);
        }

        this.send_identify(intents);
        this.identified = true;
        
        this.time_since_heartbeat_ms = 0;
        this.awaiting_ack = false;
        
        ret true;
    }

    bool resume_connection() {
        if (this.session_id.length() == 0 || this.resume_url.length() == 0) {
            ret false;
        }

        var ok = this.ws.connect(this.resume_url);
        if (!ok) {
            print("[gateway] resume connect failed: {}", this.ws.last_error());
            ret false;
        }

        var hello = this.ws.recv(10000);
        if (hello.length() == 0) {
            print("[gateway] no hello frame during resume");
            ret false;
        }

        var json = Json.new(hello);
        var hb = json.get("d.heartbeat_interval");
        if (hb.length() > 0) {
            this.heartbeat_interval_ms = to_int(hb);
        }

        this.send_resume();
        
        this.time_since_heartbeat_ms = 0;
        this.awaiting_ack = false;
        
        print("[gateway] successfully resumed connection with session_id={}", this.session_id);
        ret true;
    }

    void send_identify(intents: int) {
        var payload = format("{\"op\":2,\"d\":{\"token\":\"{}\",\"intents\":{},\"properties\":{\"os\":\"windows\",\"browser\":\"quark\",\"device\":\"quark\"}}}", this.token, intents);
        this.ws.send(payload);
    }

    void send_resume() {
        var payload = format("{\"op\":6,\"d\":{\"token\":\"{}\",\"session_id\":\"{}\",\"seq\":{}}}", this.token, this.session_id, this.seq);
        this.ws.send(payload);
    }

    void send_heartbeat() {
        var payload: str = "";
        if (this.seq < 0) {
            payload = "{\"op\":1,\"d\":null}";
        } else {
            payload = format("{\"op\":1,\"d\":{}}", this.seq);
        }
        this.ws.send(payload);
        this.awaiting_ack = true;
        this.time_since_heartbeat_ms = 0;
    }

    void handle_incoming(msg: str) {
        var json = Json.new(msg);
        var op_s = json.get("op");
        if (op_s.length() > 0) {
            var op = to_int(op_s);
            if (op == 11) {
                this.awaiting_ack = false;
            } elif (op == 1) {
                this.send_heartbeat();
            } elif (op == 0) {
                var seq_s = json.get("s");
                if (seq_s.length() > 0 && seq_s != "null") {
                    this.seq = to_int(seq_s);
                }
                var t = json.get_string("t");
                if (t == "READY") {
                    this.session_id = json.get_string("d.session_id");
                    this.resume_url = json.get_string("d.resume_gateway_url");
                }
            }
        }
    }

    str poll(sleep_ms: int) {
        var msg = this.ws.recv(100);

        if (msg.length() > 0) {
            this.handle_incoming(msg);
        }

        sleep(sleep_ms);
        this.time_since_heartbeat_ms = this.time_since_heartbeat_ms + sleep_ms + 100;

        if (this.time_since_heartbeat_ms >= this.heartbeat_interval_ms) {
            if (this.awaiting_ack && this.identified) {
                print("[gateway] no heartbeat ACK received, connection zombied");
                this.zombied = true;
                this.ws.close(1000, "heartbeat timeout");
                ret msg;
            }
            this.send_heartbeat();
        }

        ret msg;
    }

    void close() { this.ws.close(1000, "bye"); }

    bool is_open() { ret this.ws.is_open() && !this.zombied; }

    int last_close_code() { ret this.ws.last_close_code(); }

    str last_error() { ret this.ws.last_error(); }
}

// Inheritable client that lets users override event handlers.
struct DiscordClient {
    data {
        gateway: DiscordGateway,
        intents: int,
        connected: bool,
        token: str,
        auto_reconnect: bool,
        reconnect_attempts: int,
        max_reconnect_attempts: int,
        reconnect_delay_ms: int
    }

    DiscordClient new(token: str, intents: int) {
        var gw = DiscordGateway.new(token);
        ret DiscordClient { 
            gateway: gw, 
            intents: intents, 
            connected: false, 
            token: token,
            auto_reconnect: true,
            reconnect_attempts: 0,
            max_reconnect_attempts: 5,
            reconnect_delay_ms: 3000
        };
    }

    extend void on_connect() { }

    extend void on_disconnect(code: int) { }

    extend void on_message_create(msg: Message) { }

    extend void on_raw_event(event_type: str, payload: str) { }

    extend void on_heartbeat_ack() { }

    extend void on_reconnect_attempt(attempt: int, max_attempts: int) { }

    extend void on_tick() { }

    bool connect() {
        var ok = this.gateway.connect(this.intents);
        if (ok) {
            this.connected = true;
            this.reconnect_attempts = 0;
            this.on_connect();
        }
        ret ok;
    }

    bool try_reconnect() {
        if (!this.auto_reconnect) {
            ret false;
        }

        if (this.reconnect_attempts >= this.max_reconnect_attempts) {
            print("[client] max reconnection attempts reached");
            ret false;
        }

        this.reconnect_attempts = this.reconnect_attempts + 1;
        this.on_reconnect_attempt(this.reconnect_attempts, this.max_reconnect_attempts);
        
        print("[client] reconnection attempt {} of {}", this.reconnect_attempts, this.max_reconnect_attempts);
        
        sleep(this.reconnect_delay_ms);

        if (this.gateway.session_id.length() > 0) {
            print("[client] attempting to resume session");
            var ok = this.gateway.resume_connection();
            if (ok) {
                this.connected = true;
                this.reconnect_attempts = 0;
                this.on_connect();
                ret true;
            }
        }

        print("[client] attempting fresh reconnection");
        this.gateway = DiscordGateway.new(this.token);
        var ok = this.gateway.connect(this.intents);
        if (ok) {
            this.connected = true;
            this.reconnect_attempts = 0;
            this.on_connect();
            ret true;
        }

        ret false;
    }

    void run() {
        var sleep_ms = 250;

        while (true) {
            if (!this.gateway.is_open()) {
                if (!this.try_reconnect()) {
                    print("[client] connection lost and reconnection failed");
                    this.connected = false;
                    this.on_disconnect(this.gateway.last_close_code());
                    ret;
                }
            }

            var msg = this.gateway.poll(sleep_ms);
            if (msg.length() > 0) {
                var json = Json.new(msg);
                var op_s = json.get("op");
                var t = json.get_string("t");
                var op = 0;
                if (op_s.length() > 0) { op = to_int(op_s); }

                if (op == 0) {
                    this.on_raw_event(t, msg);
                    if (t == "MESSAGE_CREATE") {
                        var message = Message.new();
                        message.parse(msg);
                        message.set_token(this.token);
                        this.on_message_create(message);
                    }
                } elif (op == 11) {
                    this.on_heartbeat_ack();
                }
            }

            this.on_tick();
        }
    }

    void close() { this.gateway.close(); }
}
