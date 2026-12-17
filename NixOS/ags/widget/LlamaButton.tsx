import { App } from "astal/gtk3";

export default function LlamaButton() {
    return <button
        className="LlamaButton"
        tooltipText="Toggle Llama Server"
        setup={(self) => {
            self.clicked.connect(() => {
                App.request("toggle-llama");
            });
        }}>
        <label label="🦙" />
    </button>;
}
