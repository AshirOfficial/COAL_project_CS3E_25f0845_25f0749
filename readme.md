# Super Mario Engine — EL2003 COAL Project

A 16-bit x86 real-mode Super Mario platformer engine written in NASM assembly (`MARIO.COM`) targeting VGA Mode 13h (`320x200`, 256 colours) on DOSBox.

## Team Members & Module Breakdown
* **Ashir (25F-0845):** `.COM` memory allocation, VGA Mode 13h palette & double-buffered rendering primitives, scaled BIOS 8x8 text renderer, HUD bar, UI screens (Title, Pause, Life Lost, Game Over, Level Complete), and 9-state machine.
* **Istafa (25F-0749):** Custom `INT 09h` keyboard ISR, `INT 08h` 27.3 Hz PIT timer ISR, tile map parsing & camera scrolling, 8.8 fixed-point player physics, interactive blocks/coins/mushrooms, and Goomba/Koopa AI.

## Build & Run Instructions
1. Open **DOSBox** and mount the project directory:
   ```bat
   mount c /path/to/repo
   c:
