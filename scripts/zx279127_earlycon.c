// SPDX-License-Identifier: GPL-2.0
/*
 * Early console driver for the ZTE/ZXIC ZX279127/ZX279128 "zte,ZX279127-uart" block.
 *
 * Register layout reverse-engineered from this SoC's BootROM / stage-1 / U-Boot
 * UART init and putc/getc/tstc code (confirmed by disassembly, not guessed):
 *
 *   offset 0x04  DR    data register   - write: TX data, read: RX data
 *   offset 0x14  FR    flag register   - bit 0x20 = TX FIFO full
 *                                        bit 0x10 = RX FIFO empty
 *   offset 0x24  IBRD  integer baud rate divisor   (set once by firmware)
 *   offset 0x28  FBRD  fractional baud rate divisor
 *   offset 0x30  LCR   line control (word length / fifo enable)
 *   offset 0x34  CR    control register (UART/TX/RX enable)
 *
 * This is NOT a PL011: a real PL011 has DR at +0x00 and FR at +0x18. Passing
 * earlycon=pl011,<addr> on this chip silently fails, nothing is ever written,
 * because the generic pl011 earlycon driver reads/writes the wrong offsets.
 *
 * This driver only implements the TX side (earlycon only ever prints), and
 * assumes the baud rate / line settings already done by the BootROM / stage-1 /
 * bootloader are usable as-is (same assumption plain earlycon=uart,mmio makes).
 *
 * Usage (bootargs / kernel command line):
 *   earlycon=zx279127,mmio32,0x94405000
 * and in the DT node itself, once a real driver exists, matching on:
 *   compatible = "zte,ZX279127-uart";
 *
 * Build: drop into drivers/tty/serial/ as zx279127_earlycon.c, add
 *   obj-$(CONFIG_SERIAL_EARLYCON) += zx279127_earlycon.o
 * to drivers/tty/serial/Makefile (or add a small Kconfig/obj- line of your own),
 * and select CONFIG_SERIAL_EARLYCON in your defconfig. No other code depends on
 * this file; it only registers an earlycon setup function.
 */

#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/serial_core.h>
#include <linux/console.h>

#define ZX_UART_DR	0x04
#define ZX_UART_FR	0x14
#define ZX_UART_FR_TXFF	0x20	/* TX FIFO full */

static void zx279127_putc(struct uart_port *port, unsigned char c)
{
	unsigned int timeout = 0x20000;	/* don't spin forever on dead hw */

	while ((readl(port->membase + ZX_UART_FR) & ZX_UART_FR_TXFF) && --timeout)
		cpu_relax();

	writel(c, port->membase + ZX_UART_DR);
}

static void zx279127_early_write(struct console *con, const char *s, unsigned n)
{
	struct earlycon_device *dev = con->data;

	uart_console_write(&dev->port, s, n, zx279127_putc);
}

static int __init zx279127_earlycon_setup(struct earlycon_device *device,
					   const char *opt)
{
	if (!device->port.membase)
		return -ENODEV;

	device->con->write = zx279127_early_write;
	return 0;
}

/* matches: earlycon=zx279127,mmio32,<addr>  (or mmio,<addr> for 8-bit access) */
EARLYCON_DECLARE(zx279127, zx279127_earlycon_setup);

/* matches a "stdout-path"/"console=" that points at a DT node with this
 * compatible string, once such a node exists in your .dts:
 *   compatible = "zte,ZX279127-uart";
 */
OF_EARLYCON_DECLARE(zx279127, "zte,ZX279127-uart", zx279127_earlycon_setup);
