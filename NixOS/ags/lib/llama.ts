import { exec } from "astal"

const LlamaPath = "/home/thinky/.local/bin/ollama"

export function isLlamaRunning(): boolean {
    try {
        const out = exec(`pgrep -x ${LlamaPath}`).trim()
        return out.length > 0
    } catch {
        return false
    }
}

export function startLlama(): void {
    exec(`${LlamaPath} serve > /dev/null 2>&1 &`)
}

export function stopLlama(): void {
    exec(`pkill -x ${LlamaPath}`)
}

export function toggleLlama(): void {
    if (isLlamaRunning()) {
        stopLlama()
    } else {
        startLlama()
    }
}
