import { toggleLlama } from "../lib/llama"

export default function LlamaButton() {
    return <button
        className="LlamaButton"
        tooltipText="Toggle Llama Server"
        onClicked={() => toggleLlama()}>
        <label label="🦙" className="LlamaIcon" />
    </button>;
}
