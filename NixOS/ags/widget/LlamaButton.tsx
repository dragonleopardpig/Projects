import { toggleLlama } from "../lib/llama"

export default function LlamaButton() {
    return <button
        className="LlamaButton"
        tooltipText="Toggle Llama Server"
        setup={(self) => {
            self.clicked.connect(() => {
                toggleLlama();
            });
        }}>
        <label label="🦙" />
    </button>;
}
