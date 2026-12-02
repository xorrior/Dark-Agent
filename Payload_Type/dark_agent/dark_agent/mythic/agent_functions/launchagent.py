"""Mythic task: launchagent — manage macOS LaunchAgent persistence.

Actions:
    list                     List plists in ~/Library/LaunchAgents
    add <label> <program>    Create <label>.plist pointing at <program>
    remove <label>           Unlink <label>.plist
"""
from mythic_container.MythicCommandBase import *


class LaunchAgentArguments(TaskArguments):
    def __init__(self, command_line, **kwargs):
        super().__init__(command_line, **kwargs)
        self.args = [
            CommandParameter(
                name="action",
                type=ParameterType.String,
                description="What to do: list, add, or remove",
                parameter_group_info=[ParameterGroupInfo(
                    required=True,
                    ui_position=1
                )]
            ),
            CommandParameter(
                name="label",
                type=ParameterType.String,
                description="LaunchAgent label (plist filename without .plist)",
                parameter_group_info=[ParameterGroupInfo(
                    required=False,
                    ui_position=2
                )]
            ),
            CommandParameter(
                name="program",
                type=ParameterType.String,
                description="Program path to run (add only)",
                parameter_group_info=[ParameterGroupInfo(
                    required=False,
                    ui_position=3
                )]
            )
        ]

    async def parse_arguments(self):
        pass

    async def parse_dictionary(self, dictionary_arguments):
        # populate the declared command parameters so required-arg
        # validation passes; then derive the positional BOF args
        self.load_args_from_dictionary(dictionary_arguments)
        action = dictionary_arguments.get("action") or "list"
        label = dictionary_arguments.get("label")
        program = dictionary_arguments.get("program")
        parts = [action]
        if action in ("add", "remove") and label:
            parts.append(label)
        if action == "add" and program:
            parts.append(program)
        self.add_arg("name", "launchagent")
        self.add_arg("bof_args", " ".join(parts))


class LaunchAgentCommand(CommandBase):
    cmd = "launchagent"
    needs_admin = False
    help_cmd = "launchagent <list|add|remove> [label] [program]"
    description = (
        "Manage macOS LaunchAgent persistence: list, add, or remove "
        "plists in ~/Library/LaunchAgents"
    )
    version = 1
    author = "@nicholasromanowski"
    attackmapping = ["T1543.001"]
    argument_class = LaunchAgentArguments
    attributes = CommandAttributes(
        builtin=False,
        load_only=True,
        suggested_command=False,
        supported_os=[SupportedOS.MacOS]
    )

    async def create_go_tasking(self, taskData: PTTaskMessageAllData) -> PTTaskCreateTaskingMessageResponse:
        response = PTTaskCreateTaskingMessageResponse(
            TaskID=taskData.Task.ID,
            Success=True,
            DisplayParams=taskData.args.get_arg("bof_args")
        )
        return response

    async def process_response(self, task: PTTaskMessageAllData, response: any) -> PTTaskProcessResponseMessageResponse:
        resp = PTTaskProcessResponseMessageResponse(TaskID=task.Task.ID, Success=True)
        return resp
