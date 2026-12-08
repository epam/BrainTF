def _mock_post_comment(*_args):
    return {}


def _mock_add_award_to_note(note_id, award_name):
    return f"Mocked award '{award_name}' added to note {note_id}"


def _mock_empty_file_names(*_args):
    return []


def _mock_s3_files_deletion_response():
    return {'Deleted': [{'Key':'file'}],'Errors': [{'Key': 'forbidden_file'}]}


def _patch_specific_approval_dependencies(monkeypatch, comments, commit_calls, award_calls):
    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )


def test_handle_help_command(patched_environment, webhook_event_dummy, caplog, monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_help_message", lambda _x: {})
    handlers.handle_help_command(webhook_event_dummy)
    assert 'Processing help command...' in caplog.text


def test_handle_comment_commands_dummy_webhook(patched_environment, webhook_event_dummy, caplog, monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", lambda _x, _y: {})
    handlers.handle_comment_commands(webhook_event_dummy)
    assert 'No actionable context found in the comment.' in caplog.text


def test_handle_comment_commands_webhook_help_context(patched_environment, webhook_event_command_help_github, caplog, monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_help_message", lambda _x: {})

    def mock_add_award_to_note(note_id, award_name):
        return f"Mocked award '{award_name}' added to note {note_id}"

    monkeypatch.setattr("utilities.handlers.add_award_to_note", mock_add_award_to_note)
    handlers.handle_comment_commands(webhook_event_command_help_github)
    assert 'Help context found in the comment.' in caplog.text


def test_handle_comment_commands_webhook_help_with_rest_context(patched_environment, webhook_event_command_help_rest_context_github, caplog,
                                                                monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", lambda _x, _y: {})

    def mock_add_award_to_note(note_id, award_name):
        return f"Mocked award '{award_name}' added to note {note_id}"

    monkeypatch.setattr("utilities.handlers.add_award_to_note", mock_add_award_to_note)
    handlers.handle_comment_commands(webhook_event_command_help_rest_context_github)
    assert 'No actionable context found in the comment.' in caplog.text


def test_handle_comment_commands_webhook_bot_list_context(patched_environment, webhook_event_command_bot_list_github, caplog,
                                                          monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", _mock_post_comment)
    monkeypatch.setattr("utilities.handlers.add_award_to_note", _mock_add_award_to_note)
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", _mock_empty_file_names)
    handlers.handle_comment_commands(webhook_event_command_bot_list_github)
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Processing list command...' in caplog.text
    assert 'Prepared artifact file list: `..`.' in caplog.text


def test_handle_comment_commands_webhook_bot_list_context_no_files(patched_environment, webhook_event_command_bot_list_github, caplog,
                                                                   monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", lambda _x, _y: {})

    def mock_get_file_names_from_s3_directory(_bucket_name: str, _path_to_files: str) -> list[str]:
        return ['demo/broken/main.tf', 'demo/broken/validate.tf']

    monkeypatch.setattr("utilities.handlers.post_comment", _mock_post_comment)
    monkeypatch.setattr("utilities.handlers.add_award_to_note", _mock_add_award_to_note)
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", mock_get_file_names_from_s3_directory)
    handlers.handle_comment_commands(webhook_event_command_bot_list_github)
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Processing list command...' in caplog.text
    assert 'Prepared artifact file list: `demo/broken/main.tf`\n\n`demo/broken/validate.tf`.' in caplog.text


def test_handle_comment_commands_webhook_bot_show_context(
        patched_environment, webhook_event_command_bot_list_github, caplog, monkeypatch):
    from utilities import handlers

    show_calls = []
    webhook_event_command_bot_list_github['metadata']['comment_text'] = (
        'bot show demo/broken/main.tf demo/broken/validate.tf'
    )
    monkeypatch.setattr(
        "utilities.handlers.handle_show_command",
        lambda event, rest_comment: show_calls.append((event, rest_comment))
    )

    handlers.handle_comment_commands(webhook_event_command_bot_list_github)

    assert show_calls == [(
        webhook_event_command_bot_list_github,
        ['demo/broken/main.tf', 'demo/broken/validate.tf']
    )]
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Show context found in the comment.' in caplog.text


def test_handle_comment_commands_webhook_bot_prompt_context(
        patched_environment, webhook_event_command_bot_list_github, caplog, monkeypatch):
    from utilities import handlers

    prompt_calls = []
    award_calls = []
    webhook_event_command_bot_list_github['metadata']['comment_text'] = 'bot prompt fix this'
    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.handle_prompt_command",
        lambda event, rest_comment: prompt_calls.append((event, rest_comment))
    )

    handlers.handle_comment_commands(webhook_event_command_bot_list_github)

    assert prompt_calls == [(webhook_event_command_bot_list_github, ['fix', 'this'])]
    assert award_calls == [(webhook_event_command_bot_list_github, handlers.SUCCESS)]
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Prompt context found in the comment.' in caplog.text


def test_handle_comment_commands_webhook_bot_without_command(
        patched_environment, webhook_event_command_bot_list_github, caplog, monkeypatch):
    from utilities import handlers

    award_calls = []
    webhook_event_command_bot_list_github['metadata']['comment_text'] = 'bot'
    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )

    handlers.handle_comment_commands(webhook_event_command_bot_list_github)

    assert award_calls == [(webhook_event_command_bot_list_github, handlers.FAILURE)]
    assert 'Bot context found in the comment.' in caplog.text
    assert 'No specific bot command provided.' in caplog.text


def test_handle_show_command_specific_files(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf', 'demo/broken/validate.tf']
    )
    monkeypatch.setattr(
        "utilities.handlers.get_particular_files_from_s3_directory",
        lambda _bucket_name, _path_to_files, _file_names: [
            ('demo/broken/main.tf', 'resource "aws_instance" "example" {}')
        ]
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_show_command(
        webhook_event_command_bot_list_github,
        ['demo/broken/main.tf']
    )

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n\n'
        'Content of files corrected by AI bot\n\n'
        '---\n\n'
        '<details>\n'
        '<summary>Show content of files corrected by AI bot</summary>\n\n'
        '<br>\n\n'
        'Corrected file `demo/broken/main.tf`\n'
        '```hcl\n'
        'resource "aws_instance" "example" {}\n'
        '```\n\n\n'
        '</details>\n\n'
        '---\n'
    )]
    assert award_calls == [(webhook_event_command_bot_list_github, handlers.SUCCESS)]


def test_handle_show_command_reports_unavailable_files(patched_environment,
                                                        webhook_event_command_bot_list_github,
                                                        monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []
    particular_files_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf']
    )
    monkeypatch.setattr(
        "utilities.handlers.get_particular_files_from_s3_directory",
        lambda _bucket_name, _path_to_files, file_names: particular_files_calls.append(file_names)
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_show_command(
        webhook_event_command_bot_list_github,
        ['demo/broken/missing.tf']
    )

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> The following files are not available for approval: **demo/broken/missing.tf**.\\\n'
        '> Comment `bot list` to see corrected files currently available for approval.'
    )]
    assert particular_files_calls == []
    assert award_calls == [(webhook_event_command_bot_list_github, handlers.FAILURE)]


def test_handle_show_command_all_files(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path_to_files: [
            ('demo/broken/main.tf', 'main content'),
            ('demo/broken/validate.tf', 'validate content')
        ]
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_show_command(webhook_event_command_bot_list_github, [])

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n\n'
        'Content of files corrected by AI bot\n\n'
        '---\n\n'
        '<details>\n'
        '<summary>Show content of files corrected by AI bot</summary>\n\n'
        '<br>\n\n'
        'Corrected file `demo/broken/main.tf`\n```hcl\nmain content\n```\n\n'
        'Corrected file `demo/broken/validate.tf`\n```hcl\nvalidate content\n```\n\n\n'
        '</details>\n\n'
        '---\n'
    )]
    assert award_calls == [(webhook_event_command_bot_list_github, handlers.SUCCESS)]


def test_handle_show_command_reports_no_files(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path_to_files: []
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_show_command(webhook_event_command_bot_list_github, [])

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> There are no corrected files available for approval.\\\n'
        '> Comment `bot list` to check available files.'
    )]
    assert award_calls == [(webhook_event_command_bot_list_github, handlers.SUCCESS)]


def test_handle_comment_commands_webhook_bot_approve_context_missing(patched_environment,
        webhook_event_command_bot_approve_context_missing_all_github, caplog,
        monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", _mock_post_comment)
    monkeypatch.setattr("utilities.handlers.add_award_to_note", _mock_add_award_to_note)
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", _mock_empty_file_names)
    handlers.handle_comment_commands(webhook_event_command_bot_approve_context_missing_all_github)
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Unknown bot command: approve' in caplog.text


def test_handle_comment_commands_webhook_bot_approve_all_context(patched_environment,
        webhook_event_command_bot_approve_all_context_github, caplog,
        monkeypatch):
    from utilities import handlers
    monkeypatch.setattr("utilities.handlers.post_comment", _mock_post_comment)
    monkeypatch.setattr("utilities.handlers.add_award_to_note", _mock_add_award_to_note)
    monkeypatch.setattr("utilities.handlers.get_all_files_from_s3_directory", _mock_empty_file_names)
    handlers.handle_comment_commands(webhook_event_command_bot_approve_all_context_github)
    assert 'Bot context found in the comment.' in caplog.text
    assert 'Approve context found in the comment.' in caplog.text
    assert 'Processing approve command...' in caplog.text
    assert 'Approving all corrected files...' in caplog.text


def test_build_approval_commit_message_uses_files_only(patched_environment):
    from utilities.handlers import build_approval_commit_message

    result = build_approval_commit_message(
        ['demo/broken/main.tf', 'demo/broken/validate.tf']
    )

    assert result == 'AI-bot fixed issues in files demo/broken/main.tf,\ndemo/broken/validate.tf'
    assert max(len(line) for line in result.splitlines()) <= 72


def test_build_approval_commit_message_uses_file_for_single_item(patched_environment):
    from utilities.handlers import build_approval_commit_message

    result = build_approval_commit_message(['demo/broken/main.tf'])

    assert result == 'AI-bot fixed issues in the file demo/broken/main.tf'
    assert max(len(line) for line in result.splitlines()) <= 72


def test_build_approval_commit_message_wraps_and_truncates_long_file_list(patched_environment):
    from utilities.handlers import build_approval_commit_message

    approved_files = [f"demo/file-{index:011}.tf" for index in range(38)]

    result = build_approval_commit_message(approved_files)

    assert len(result) <= 1000
    assert '\n' in result
    assert max(len(line) for line in result.splitlines()) <= 72
    assert result.endswith('and others')
    assert result.startswith('AI-bot fixed issues in files')


def test_render_approval_commit_message_wraps_and_appends_suffix(patched_environment):
    from utilities.handlers import render_approval_commit_message

    approved_files = [f"demo/file-{index:011}.tf" for index in range(3)]

    result = render_approval_commit_message(approved_files, include_suffix=True)

    assert '\n' in result
    assert max(len(line) for line in result.splitlines()) <= 72
    assert result.endswith('and others')
    assert result.startswith('AI-bot fixed issues in files')


def test_handle_prompt_command_persists_metadata_when_missing(monkeypatch):
    from utilities import handlers

    event = {}

    monkeypatch.setattr("utilities.handlers.get_context_memory_window", lambda _event: [])
    monkeypatch.setattr(
        "utilities.handlers.generate_response_ai",
        lambda _messages: {
            "message": "done",
            "tokens": {
                "prompt_tokens": 1,
                "completion_tokens": 1,
                "total_tokens": 2,
            },
        },
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda _event, _message: {})
    monkeypatch.setattr("utilities.handlers.handle_ai_response_message", lambda _event: None)
    monkeypatch.setattr("utilities.handlers.create_context_memory_window", lambda _event: None)

    handlers.handle_prompt_command(event, ["fix", "this"])

    assert "metadata" in event
    assert event["metadata"]["prompt"] == "fix this"
    assert event["metadata"]["ai_response"] == "done"


def test_handle_approve_command_all_uses_generated_commit_message(patched_environment,
                                                                  webhook_event_command_bot_approve_all_context_github,
                                                                  monkeypatch):
    from utilities import handlers

    commit_calls = []
    delete_calls = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path_to_files: [('demo/broken/main.tf', 'content')]
    )
    monkeypatch.setattr("utilities.handlers.check_files_exist_in_repo", lambda _event, _files: True)
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )
    monkeypatch.setattr(
        "utilities.handlers.delete_files_from_s3",
        lambda bucket_name, path_to_files: delete_calls.append((bucket_name, path_to_files))
    )

    handlers.handle_approve_command(webhook_event_command_bot_approve_all_context_github, ['all'])

    assert commit_calls == [
        (
            [('demo/broken/main.tf', 'content')],
            'AI-bot fixed issues in the file demo/broken/main.tf'
        )
    ]
    assert len(delete_calls) == 1
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.SUCCESS)]


def test_handle_approve_command_all_stops_when_repo_check_fails(patched_environment,
                                                                webhook_event_command_bot_approve_all_context_github,
                                                                monkeypatch):
    from utilities import handlers

    commit_calls = []
    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path_to_files: [('demo/broken/main.tf', 'content')]
    )
    monkeypatch.setattr("utilities.handlers.check_files_exist_in_repo", lambda _event, _files: False)
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_approve_command(webhook_event_command_bot_approve_all_context_github, ['all'])

    assert commit_calls == []
    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> The following files do not exist in the repository: **demo/broken/main.tf**.\\\n'
        '> BrainTF cannot create new files in the repository; it can only modify existing ones.'
    )]
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.FAILURE)]


def test_handle_approve_command_all_reports_no_available_files(patched_environment,
                                                               webhook_event_command_bot_approve_all_context_github,
                                                               monkeypatch):
    from utilities import handlers

    commit_calls = []
    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path_to_files: []
    )
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_approve_command(webhook_event_command_bot_approve_all_context_github, ['all'])

    assert commit_calls == []
    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> There are no corrected files available for approval.\\\n'
        '> Comment `bot list` to check available files.'
    )]
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.FAILURE)]


def test_handle_approve_command_specific_checks_repo_before_commit(patched_environment,
                                                                   webhook_event_command_bot_approve_all_context_github,
                                                                   monkeypatch):
    from utilities import handlers

    commit_calls = []
    comments = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf']
    )
    monkeypatch.setattr("utilities.handlers.check_files_exist_in_repo", lambda _event, _files: False)
    monkeypatch.setattr(
        "utilities.handlers.get_particular_files_from_s3_directory",
        lambda _bucket_name, _path_to_files, _file_names: [('demo/broken/main.tf', 'content')]
    )
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_approve_command(webhook_event_command_bot_approve_all_context_github, ['demo/broken/main.tf'])

    assert commit_calls == []
    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> The following files do not exist in the repository: **demo/broken/main.tf**.\\\n'
        '> BrainTF cannot create new files in the repository; it can only modify existing ones.'
    )]
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.FAILURE)]


def test_handle_approve_command_specific_reports_single_unavailable_file(
        patched_environment, webhook_event_command_bot_approve_all_context_github, monkeypatch):
    from utilities import handlers

    comments = []
    commit_calls = []
    award_calls = []

    _patch_specific_approval_dependencies(monkeypatch, comments, commit_calls, award_calls)
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf']
    )

    handlers.handle_approve_command(
        webhook_event_command_bot_approve_all_context_github,
        ['demo/broken/missing.tf']
    )

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> The following files are not available for approval: **demo/broken/missing.tf**.\\\n'
        '> Comment `bot list` to see corrected files currently available for approval.'
    )]
    assert commit_calls == []
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.FAILURE)]


def test_handle_approve_command_specific_reports_all_unavailable_files(
        patched_environment, webhook_event_command_bot_approve_all_context_github, monkeypatch):
    from utilities import handlers

    comments = []
    commit_calls = []
    award_calls = []

    _patch_specific_approval_dependencies(monkeypatch, comments, commit_calls, award_calls)
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf']
    )

    handlers.handle_approve_command(
        webhook_event_command_bot_approve_all_context_github,
        ['demo/broken/main.tf', 'demo/broken/first.tf', 'demo/broken/second.tf']
    )

    assert comments == [(
        ':information_source: AI Bot message\n\n'
        '---\n'
        '> :no_entry: Not available\\\n'
        '> The following files are not available for approval: '
        '**demo/broken/first.tf, demo/broken/second.tf**.\\\n'
        '> Comment `bot list` to see corrected files currently available for approval.'
    )]
    assert commit_calls == []
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.FAILURE)]


def test_handle_approve_command_specific_deletes_artifacts_after_commit(patched_environment,
                                                                       webhook_event_command_bot_approve_all_context_github,
                                                                       monkeypatch):
    from utilities import handlers

    commit_calls = []
    delete_calls = []
    award_calls = []

    monkeypatch.setattr(
        "utilities.handlers.add_award_to_note",
        lambda event, award: award_calls.append((event, award))
    )
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path_to_files: ['demo/broken/main.tf', 'demo/broken/validate.tf']
    )
    monkeypatch.setattr("utilities.handlers.check_files_exist_in_repo", lambda _event, _files: True)
    monkeypatch.setattr(
        "utilities.handlers.get_particular_files_from_s3_directory",
        lambda _bucket_name, _path_to_files, _file_names: [('demo/broken/main.tf', 'content')]
    )
    monkeypatch.setattr(
        "utilities.handlers.commit_files_to_branch",
        lambda event, files, commit_message: commit_calls.append((files, commit_message))
    )
    monkeypatch.setattr(
        "utilities.handlers.delete_files_from_s3",
        lambda bucket_name, path_to_files: delete_calls.append((bucket_name, path_to_files))
    )

    handlers.handle_approve_command(webhook_event_command_bot_approve_all_context_github, ['demo/broken/main.tf'])

    assert commit_calls == [
        (
            [('demo/broken/main.tf', 'content')],
            'AI-bot fixed issues in the file demo/broken/main.tf'
        )
    ]
    assert delete_calls == [('artifacts_bucket', 'artifacts/32/')]
    assert award_calls == [(webhook_event_command_bot_approve_all_context_github, handlers.SUCCESS)]


def test_handle_bot_commands_dispatches_diff(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    diff_calls = []
    monkeypatch.setattr("utilities.handlers.handle_diff_command", lambda event, rest: diff_calls.append(rest))

    handlers.handle_bot_commands(webhook_event_command_bot_list_github, ['diff', 'demo/broken/main.tf'])

    assert diff_calls == [['demo/broken/main.tf']]


def test_handle_diff_command_specific_files(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []

    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr(
        "utilities.handlers.get_file_names_from_s3_directory",
        lambda _bucket_name, _path: ['demo/broken/main.tf', 'demo/broken/gone.tf']
    )
    monkeypatch.setattr(
        "utilities.handlers.get_particular_files_from_s3_directory",
        lambda _bucket_name, _path, _names: [
            ('demo/broken/main.tf', 'a = 1\nb = 3\n'),
            ('demo/broken/gone.tf', 'x = 1\n'),
        ]
    )
    monkeypatch.setattr(
        "utilities.handlers.get_files_content_from_repo",
        lambda _event, _paths: {'demo/broken/main.tf': 'a = 1\nb = 2\n', 'demo/broken/gone.tf': None}
    )
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_diff_command(
        webhook_event_command_bot_list_github, ['demo/broken/main.tf', 'demo/broken/gone.tf']
    )

    assert len(comments) == 1
    assert (
        'Diff for corrected file `demo/broken/main.tf`\n```diff\n'
        '--- a/demo/broken/main.tf\n+++ b/demo/broken/main.tf\n'
        '@@ -1,2 +1,2 @@\n a = 1\n-b = 2\n+b = 3\n```'
    ) in comments[0]
    assert 'File `demo/broken/gone.tf` does not exist in the branch.' in comments[0]
    assert award_calls == [handlers.SUCCESS]


def test_handle_diff_command_no_differences(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: None)
    monkeypatch.setattr(
        "utilities.handlers.get_all_files_from_s3_directory",
        lambda _bucket_name, _path: [('demo/broken/main.tf', 'same')]
    )
    monkeypatch.setattr("utilities.handlers.get_files_content_from_repo", lambda _e, _p: {'demo/broken/main.tf': 'same'})
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_diff_command(webhook_event_command_bot_list_github, [])

    assert '```diff\nNo differences.\n```' in comments[0]


def test_handle_diff_command_reports_unavailable_files(patched_environment,
                                                        webhook_event_command_bot_list_github,
                                                        monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda _b, _p: ['demo/broken/main.tf'])
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_diff_command(webhook_event_command_bot_list_github, ['demo/broken/missing.tf'])

    assert 'demo/broken/missing.tf' in comments[0]
    assert award_calls == [handlers.FAILURE]


def test_handle_diff_command_reports_no_files(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers

    comments = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: None)
    monkeypatch.setattr("utilities.handlers.get_all_files_from_s3_directory", lambda _b, _p: [])
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_diff_command(webhook_event_command_bot_list_github, [])

    assert 'Not available' in comments[0]

def _mock_delete_files_from_s3(file_names_for_deletion, name_list):
    response = _mock_s3_files_deletion_response()
    name_list.append(file_names_for_deletion)
    return response

def test_handle_flush_command(patched_environment,
                                        webhook_event_command_bot_list_github,
                                        monkeypatch):
    from utilities import handlers

    comments = []
    name_list = []
    award_calls = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.delete_files_from_s3"
                        , lambda bucket_name, path_to_files, file_names: _mock_delete_files_from_s3(file_names, name_list))
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda artifacts_bucket, path_to_files_for_deletion: ["file"])

    handlers.handle_flush_command(webhook_event_command_bot_list_github, ["*"])

    assert '\n\n`file`' in comments[0]
    assert name_list == [None]
    assert award_calls == [handlers.SUCCESS]

def test_handle_flush_all_command(patched_environment,
                                        webhook_event_command_bot_list_github,
                                        monkeypatch):
    from utilities import handlers

    comments = []
    award_calls = []
    name_list = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.delete_files_from_s3"
                        , lambda bucket_name, path_to_files, file_names: _mock_delete_files_from_s3(file_names, name_list))
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda artifacts_bucket, path_to_files_for_deletion: ["file"])

    handlers.handle_flush_command(webhook_event_command_bot_list_github, ["all"])

    assert '\n\n`file`' in comments[0]
    assert name_list == [None]
    assert award_calls == [handlers.SUCCESS]

def test_handle_flush_command_path_without_files(patched_environment,
                                        webhook_event_command_bot_list_github,
                                        monkeypatch,
                              caplog):
    from utilities import handlers

    comments = []
    award_calls = []
    name_list = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda artifacts_bucket, path_to_files_for_deletion: [])
    monkeypatch.setattr("utilities.handlers.delete_files_from_s3"
                        , lambda bucket_name, path_to_files, file_names: _mock_delete_files_from_s3(file_names, name_list))

    handlers.handle_flush_command(webhook_event_command_bot_list_github, ["all"])
    assert 'No corrected files found in artifact s3 bucket' in caplog.text
    assert award_calls == [handlers.SUCCESS]

def test_handle_bot_commands_absent_files(patched_environment,
                                        webhook_event_command_bot_list_github,
                                        monkeypatch,
                              caplog):
    from utilities import handlers

    comments = []
    award_calls = []
    name_list = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))
    monkeypatch.setattr("utilities.handlers.delete_files_from_s3"
                        , lambda bucket_name, path_to_files, file_names: _mock_delete_files_from_s3(file_names, name_list))
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda artifacts_bucket, path_to_files_for_deletion: [])

    handlers.handle_flush_command(webhook_event_command_bot_list_github, ["allfile"])
    assert "Files requested for deletion are not available in s3 bucket" in caplog.text
    assert award_calls == [handlers.FAILURE]

def test_handle_bot_commands_exception(patched_environment, webhook_event_command_bot_list_github,
                                       monkeypatch, caplog):
    from utilities import handlers
    from utilities.exceptions import CommonException

    def throw_common_exception(*data):
        raise CommonException("")

    award_calls = []
    comments = []
    monkeypatch.setattr("utilities.handlers.add_award_to_note", lambda event, award: award_calls.append(award))
    monkeypatch.setattr("utilities.handlers.delete_files_from_s3"
                        , throw_common_exception)
    monkeypatch.setattr("utilities.handlers.get_file_names_from_s3_directory", lambda artifacts_bucket, path_to_files_for_deletion: ["file"])
    monkeypatch.setattr("utilities.handlers.post_comment", lambda event, body: comments.append(body))

    handlers.handle_flush_command(webhook_event_command_bot_list_github, ["*"])
    assert award_calls == [handlers.FAILURE]
    assert "An error occurred while trying to delete files from S3." in caplog.text

def test_handle_bot_commands_dispatches_flush(patched_environment, webhook_event_command_bot_list_github, monkeypatch):
    from utilities import handlers
    flush_calls = []
    monkeypatch.setattr("utilities.handlers.handle_flush_command", lambda event, rest:flush_calls.append(rest))

    handlers.handle_bot_commands(webhook_event_command_bot_list_github, ['flush', 'demo/broken/main.tf'])
    assert flush_calls == [['demo/broken/main.tf']]
