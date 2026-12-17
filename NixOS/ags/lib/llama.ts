import { execAsync } from "astal"

const SVC = "ollama.service"

async function isLlamaRunning(): Promise<boolean> {
    try {
        const out = await execAsync(["systemctl", "--user", "is-active", SVC])
        return out.trim() === "active"
    } catch {
        return false
    }
}

export async function toggleLlama(): Promise<void> {
    const running = await isLlamaRunning()
    try {
        await execAsync(["systemctl", "--user", running ? "stop" : "start", SVC])
    } catch (e) {
        console.error("toggle ollama failed:", e)
    }
}
