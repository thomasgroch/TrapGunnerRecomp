//! Porta de controle/memory card (SIO0): controle digital nas duas portas,
//! memory card de 128 KB na porta 1 (o host carrega/salva `card`).
const Psx = @import("psx.zig").Psx;

pub const CARD_SIZE = 128 * 1024;

/// Cartão vazio já formatado (diretório com 15 blocos livres).
pub fn formattedCard() [CARD_SIZE]u8 {
    @setEvalBranchQuota(100_000);
    var c: [CARD_SIZE]u8 = @splat(0);
    c[0] = 'M';
    c[1] = 'C';
    for (1..36) |f| {
        const fr = c[f * 128 ..][0..128];
        if (f < 16) fr[0] = 0xA0 else @memset(fr[0..4], 0xFF);
        fr[8] = 0xFF;
        fr[9] = 0xFF;
    }
    for (0..36) |f| {
        var x: u8 = 0;
        for (c[f * 128 ..][0..127]) |b| x ^= b;
        c[f * 128 + 127] = x;
    }
    @memcpy(c[63 * 128 ..][0..128], c[0..128]);
    return c;
}

pub const Sio = struct {
    ctrl: u16 = 0,
    mode: u16 = 0,
    baud: u16 = 0,
    rx: u8 = 0xFF,
    rx_full: bool = false,
    ack: bool = false,
    irq_at: u64 = 0,
    step: u8 = 0,
    device: u8 = 0, // 0=nenhum, 1=pad, 2=memory card
    card: [CARD_SIZE]u8 = formattedCard(),
    /// Setado a cada setor gravado; o host salva e zera.
    card_dirty: bool = false,
    card_flag: u8 = 0x08, // bit 3: "ainda não houve escrita desde o boot"
    card_cmd: u8 = 0,
    card_addr: u16 = 0,
    card_chk: u8 = 0,
    card_prev: u8 = 0,
    /// Botões (ativo em nível baixo) por porta, fornecidos pelo host.
    buttons: [2]u16 = .{ 0xFFFF, 0xFFFF },
    connected: [2]bool = .{ true, false },
    dbg_reads: u32 = 0,
    irq_flag: bool = false,
    xlog: [64][5]u32 = undefined,
    xlog_n: u32 = 0,
    xlog_arm: bool = false,

    pub fn read(self: *Sio, off: u32, size: u8) u32 {
        _ = size;
        return switch (off) {
            0x0 => blk: {
                const v = self.rx;
                self.rx_full = false;
                self.rx = 0xFF;
                break :blk v;
            },
            0x4 => blk: {
                var s: u32 = 0x5; // TX pronto
                if (self.rx_full) s |= 0x2;
                // bit 7 = nível da linha /ACK. No hardware o ACK é um pulso curto
                // (~100 ciclos); o driver espera a linha voltar a 0 depois de
                // reconhecer o IRQ. O pulso em si é entregue via I_STAT bit 7.
                if (self.irq_flag) s |= 0x200;
                break :blk s;
            },
            0x8 => self.mode,
            0xA => self.ctrl,
            0xE => self.baud,
            else => 0,
        };
    }

    pub fn write(self: *Sio, off: u32, v: u32, size: u8, psx: *Psx) void {
        _ = size;
        switch (off) {
            0x0 => self.transfer(@truncate(v), psx),
            0x8 => self.mode = @truncate(v),
            0xA => {
                self.ctrl = @truncate(v);
                if (v & 0x40 != 0) { // reset
                    self.ctrl = 0;
                    self.step = 0;
                }
                if (v & 0x10 != 0) { // ack de IRQ
                    self.irq_flag = false;
                    self.ack = false;
                }
                if (v & 0x2 == 0) { // /SEL desativado: fim da transação
                    self.step = 0;
                    self.device = 0;
                }
            },
            0xE => self.baud = @truncate(v),
            else => {},
        }
    }

    fn transfer(self: *Sio, b: u8, psx: *Psx) void {
        const port: usize = if (self.ctrl & 0x2000 != 0) 1 else 0;
        var reply: u8 = 0xFF;
        var do_ack = false;
        if (self.step == 0) {
            if (b == 0x01 and self.connected[port]) {
                self.dbg_reads += 1;
                self.device = 1;
                reply = 0xFF;
                do_ack = true;
                self.step = 1;
            } else if (b == 0x81 and port == 0) {
                self.device = 2;
                do_ack = true;
                self.step = 1;
            } else {
                self.device = 0;
            }
        } else if (self.device == 2) {
            do_ack = self.cardStep(b, &reply);
            self.step += 1;
            if (!do_ack) {
                self.step = 0;
                self.device = 0;
            }
        } else if (self.device == 1) {
            const btn = self.buttons[port];
            switch (self.step) {
                1 => {
                    reply = 0x41; // ID: controle digital
                    do_ack = true;
                },
                2 => {
                    reply = 0x5A;
                    do_ack = true;
                },
                3 => {
                    reply = @truncate(btn);
                    do_ack = true;
                },
                4 => {
                    reply = @truncate(btn >> 8);
                    do_ack = false;
                },
                else => {},
            }
            self.step += 1;
            if (!do_ack) {
                self.step = 0;
                self.device = 0;
            }
        }
        self.rx = reply;
        self.rx_full = true;
        if (self.xlog_arm and self.xlog_n < 64) {
            self.xlog[self.xlog_n] = .{ b, reply, @intFromBool(do_ack), self.ctrl, @truncate(psx.cycles) };
            self.xlog_n += 1;
        }
        if (do_ack) self.irq_at = psx.cycles + 170;
    }

    /// Protocolo de leitura ("R") e escrita ("W") de setor de 128 bytes.
    /// Retorna se há ACK (o último byte da transação não tem).
    fn cardStep(self: *Sio, b: u8, reply: *u8) bool {
        const st = self.step;
        if (st == 1) {
            if (b != 'R' and b != 'W') return false; // "S" (ID) etc.: não suportado
            self.card_cmd = b;
            reply.* = self.card_flag;
            return true;
        }
        switch (st) {
            2 => reply.* = 0x5A,
            3 => reply.* = 0x5D,
            4 => {
                reply.* = 0x00;
                self.card_addr = @as(u16, b) << 8;
            },
            5 => {
                reply.* = @truncate(self.card_addr >> 8);
                self.card_addr = (self.card_addr | b) & 0x3FF;
                self.card_chk = @as(u8, @truncate(self.card_addr >> 8)) ^ @as(u8, @truncate(self.card_addr));
            },
            else => {},
        }
        if (st <= 5) {
            self.card_prev = b;
            return true;
        }
        const base = @as(usize, self.card_addr) * 128;
        if (self.card_cmd == 'R') {
            switch (st) {
                6 => reply.* = 0x5C,
                7 => reply.* = 0x5D,
                8 => reply.* = @truncate(self.card_addr >> 8),
                9 => reply.* = @truncate(self.card_addr),
                10...137 => {
                    reply.* = self.card[base + st - 10];
                    self.card_chk ^= reply.*;
                },
                138 => reply.* = self.card_chk,
                else => {
                    reply.* = 0x47;
                    return false;
                },
            }
            return true;
        }
        // 'W'
        switch (st) {
            6...133 => {
                reply.* = self.card_prev;
                self.card[base + st - 6] = b;
                self.card_chk ^= b;
            },
            134 => {
                reply.* = self.card_prev;
                self.card_chk ^= b; // 0 se o checksum do jogo bate
            },
            135 => reply.* = 0x5C,
            136 => reply.* = 0x5D,
            else => {
                reply.* = if (self.card_chk == 0) 0x47 else 0x4E;
                self.card_flag = 0;
                self.card_dirty = true;
                return false;
            },
        }
        self.card_prev = b;
        return true;
    }

    pub fn tick(self: *Sio, psx: *Psx) void {
        if (self.irq_at != 0 and psx.cycles >= self.irq_at) {
            self.irq_at = 0;
            self.ack = true;
            if (self.ctrl & 0x1000 != 0) {
                self.irq_flag = true;
                psx.raise(.pad);
            }
        }
    }
};

test "memory card write then read" {
    var p: Psx = .{};
    const io = &p.sio;
    io.ctrl = 0x0002;
    const sendAll = struct {
        fn f(s: *Sio, px: *Psx, bytes: []const u8, out: []u8) void {
            for (bytes, 0..) |b, i| {
                s.transfer(b, px);
                out[i] = s.rx;
            }
        }
    }.f;
    var w: [138]u8 = undefined;
    var r: [140]u8 = undefined;
    var cmd: [138]u8 = @splat(0);
    cmd[0] = 0x81; cmd[1] = 'W'; cmd[4] = 0x01; cmd[5] = 0x23;
    var chk: u8 = 0x01 ^ 0x23;
    for (0..128) |i| { cmd[6 + i] = @truncate(i * 3); chk ^= cmd[6 + i]; }
    cmd[134] = chk;
    sendAll(io, &p, &cmd, &w);
    try @import("std").testing.expectEqual(@as(u8, 0x47), w[137]);
    try @import("std").testing.expect(io.card_dirty);
    var rc: [140]u8 = @splat(0);
    rc[0] = 0x81; rc[1] = 'R'; rc[4] = 0x01; rc[5] = 0x23;
    sendAll(io, &p, &rc, &r);
    try @import("std").testing.expectEqual(@as(u8, 0x00), r[1]); // flag limpo após escrita
    try @import("std").testing.expectEqualSlices(u8, cmd[6..134], r[10..138]);
    try @import("std").testing.expectEqual(chk, r[138]);
    try @import("std").testing.expectEqual(@as(u8, 0x47), r[139]);
}
