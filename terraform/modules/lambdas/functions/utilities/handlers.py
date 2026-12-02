import difflib
import textwrap
from typing import Any

from config import config
from utilities.ai.chat_completions import generate_response_ai
from utilities.ai.context import create_context_memory_window, get_context_memory_window
from utilities.aws import (
    delete_files_from_s3,
    get_all_files_from_s3_directory,
    get_file_names_from_s3_directory,
    get_particular_files_from_s3_directory,
    upload_files_to_s3,
)
from utilities.exceptions import CommonException, InvalidEventMetadata
from utilities.logger import logger
from utilities.messages import (
    AI_RESPONSE_MESSAGE,
    DELETION_FILES_FAILURE_MESSAGE,
    DIFF_FILES_MESSAGE,
    FILES_NOT_IN_REPO_MESSAGE,
    FLUSH_FILES_MESSAGE,
    LIST_FILES_MESSAGE,
    NO_APPROVAL_FILES_MESSAGE,
    NO_DELETION_FILES_MESSAGE,
    SHOW_FILES_MESSAGE,
    UNAVAILABLE_APPROVAL_FILES_MESSAGE,
    UNAVAILABLE_DELETION_FILES_MESSAGE,
)
from utilities.parsers import parse_hcl_blocks
from utilities.vcs import (
    FAILURE,
    SUCCESS,
    add_award_to_note,
    check_files_exist_in_repo,
    commit_files_to_branch,
    get_files_content_from_repo,
    post_comment,
    post_help_message,
)


def handle_ai_response_message(event: dict[str, Any]) -> None:
    """Process an AI response and upload extracted HCL blocks to S3.

    The function reads the AI response from event metadata, extracts HCL blocks,
    and replaces the current artifacts for the associated merge or pull request
    when blocks are found.

    Args:
        event: Event payload containing metadata with ``ai_response`` and
            ``merge_or_pull_req_id``.

    Raises:
        InvalidEventMetadata: If the merge or pull request ID is missing.
    """
    response_message = event.get('metadata', {}).get('ai_response')
    if not response_message:
        logger.debug("No AI response message found in event metadata.")
        return
    filenames_with_hcl_blocks: dict[str, str] = parse_hcl_blocks(response_message)
    if filenames_with_hcl_blocks:
        logger.debug(f"Extracted HCL blocks from AI response: {filenames_with_hcl_blocks}.")
        pull_number = event.get('metadata', {}).get('merge_or_pull_req_id')
        if not pull_number:
            raise InvalidEventMetadata("Pull/Merge request ID not found in the event metadata.")
        path_to_artifacts = f"{config.path_to_artifacts}/{pull_number}/"
        delete_files_from_s3(config.artifacts_bucket, path_to_artifacts)
        logger.debug(
            f"Uploading generated files to S3 bucket '{config.artifacts_bucket}' "
            f"for pull/merge request #{pull_number}."
        )
        upload_files_to_s3(config.artifacts_bucket, pull_number, filenames_with_hcl_blocks)


def handle_help_command(event: dict[str, Any]) -> None:
    """Handle the ``help`` bot command.

    Args:
        event: Event payload for the current comment or webhook update.
    """
    logger.info('Processing help command...')
    post_help_message(event)


def handle_comment_commands(event: dict[str, Any]) -> None:
    """Dispatch a comment to the matching bot handler.

    Args:
        event: Event payload containing ``comment_text`` in metadata.
    """
    comment_context, *rest_comment = event.get('metadata', {}).get('comment_text', '_').split()
    logger.debug(f"Parsed comment context: {comment_context}")
    if comment_context == 'bot':
        logger.info('Bot context found in the comment.')
        handle_bot_commands(event, rest_comment)

    elif comment_context == 'help' and not rest_comment:

        logger.info('Help context found in the comment.')
        add_award_to_note(event, SUCCESS)
        handle_help_command(event)

    else:
        logger.info('No actionable context found in the comment.')


def handle_list_command(event: dict[str, Any]) -> None:
    """Handle the ``list`` bot command.

    Args:
        event: Event payload used to locate the current artifact directory.
    """
    logger.info('Processing list command...')
    merge_request_id = event.get('metadata', {}).get('merge_or_pull_req_id')
    path_to_mr_artifacts = f"{config.path_to_artifacts}/{merge_request_id}/"
    file_names = get_file_names_from_s3_directory(config.artifacts_bucket, path_to_mr_artifacts)
    if file_names:
        files_list = '\n\n'.join(f"`{file_name}`" for file_name in file_names)
    else:
        files_list = '`..`'

    logger.debug(f"Prepared artifact file list: {files_list}.")
    post_comment(event, LIST_FILES_MESSAGE.format(files_list=files_list))


def render_show_message(files_with_content: list[tuple[str, str]]) -> str:
    """Render the ``show`` command comment for the given artifact files.

    Args:
        files_with_content: Pairs of ``(file_name, file_content)`` to display.

    Returns:
        The comment body with each file rendered as an ``hcl`` code block.
    """
    files_list = ''.join(
        f"Corrected file `{file_name}`\n```hcl\n{file_content}\n```\n\n"
        for file_name, file_content in files_with_content
    )
    return SHOW_FILES_MESSAGE.format(files_list=files_list)


def handle_show_command(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Handle the ``show`` bot command.

    Note:
        ``show`` is informational, so having no artifacts is not an error (``SUCCESS``).
        Unlike ``handle_approve_command``, which reacts with ``FAILURE`` in that case.

    Args:
        rest_comment: File names supplied by the user.
        event: Event payload used to locate the current artifact directory.
    """
    logger.info('Processing show command...')

    merge_or_pull_req_id = event["metadata"]["merge_or_pull_req_id"]
    path_to_files_for_approval = f"{config.path_to_artifacts}/{merge_or_pull_req_id}/"

    if rest_comment:

        available_files: list[str] = get_file_names_from_s3_directory(config.artifacts_bucket,
                                                                      path_to_files_for_approval)

        wrong_files = [file_name for file_name in rest_comment if file_name not in available_files]

        if wrong_files:
            logger.warning(f"Files requested to show are not available in s3 bucket: {wrong_files}")
            unavailable_files = ', '.join(wrong_files)
            add_award_to_note(event, FAILURE)
            post_comment(event, UNAVAILABLE_APPROVAL_FILES_MESSAGE.format(unavailable_files=unavailable_files))
        else:

            add_award_to_note(event, SUCCESS)

            file_names_with_content: list[tuple[str, str]] = get_particular_files_from_s3_directory(
                config.artifacts_bucket, path_to_files_for_approval, rest_comment
            )

            post_comment(event, render_show_message(file_names_with_content))

    else:

        add_award_to_note(event, SUCCESS)

        file_names_with_content: list[tuple[str, str]] = get_all_files_from_s3_directory(
            config.artifacts_bucket, path_to_files_for_approval
        )

        logger.debug(f"Corrected files from S3 artifacts with its content: {file_names_with_content}")

        if file_names_with_content:

            post_comment(event, render_show_message(file_names_with_content))

        else:
            logger.warning('No corrected files found in artifact s3 bucket')
            post_comment(event, NO_APPROVAL_FILES_MESSAGE)


def render_diff_message(files_with_content: list[tuple[str, str]], repo_contents: dict[str, str | None]) -> str:
    """Render the ``diff`` command comment for the given artifact files.

    Args:
        files_with_content: Pairs of ``(file_name, corrected_content)`` from the S3 artifacts.
        repo_contents: Current branch content per file name, ``None`` if the file is missing.

    Returns:
        The comment body with each file rendered as a ``diff`` code block, which VCS
        markdown colors (red for removed lines, green for added ones).
    """
    rendered_files: list[str] = []
    for file_name, corrected_content in files_with_content:
        current_content = repo_contents.get(file_name)
        if current_content is None:
            rendered_files.append(f"File `{file_name}` does not exist in the branch.\n\n")
            continue
        diff_lines = list(difflib.unified_diff(
            current_content.splitlines(),
            corrected_content.splitlines(),
            fromfile=f"a/{file_name}",
            tofile=f"b/{file_name}",
            lineterm='',
        ))
        diff_text = '\n'.join(diff_lines) if diff_lines else 'No differences.'
        rendered_files.append(f"Diff for corrected file `{file_name}`\n```diff\n{diff_text}\n```\n\n")
    return DIFF_FILES_MESSAGE.format(files_list=''.join(rendered_files))


def handle_diff_command(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Handle the ``diff`` bot command.

    Note:
        Like ``show``, ``diff`` is informational, so having no artifacts is not an error (``SUCCESS``).

    Args:
        event: Event payload used to locate the current artifact directory and the repository.
        rest_comment: File names supplied by the user.
    """
    logger.info('Processing diff command...')

    merge_or_pull_req_id = event["metadata"]["merge_or_pull_req_id"]
    path_to_files_for_approval = f"{config.path_to_artifacts}/{merge_or_pull_req_id}/"

    if rest_comment:
        available_files: list[str] = get_file_names_from_s3_directory(config.artifacts_bucket,
                                                                      path_to_files_for_approval)
        wrong_files = [file_name for file_name in rest_comment if file_name not in available_files]

        if wrong_files:
            logger.warning(f"Files requested to diff are not available in s3 bucket: {wrong_files}")
            add_award_to_note(event, FAILURE)
            post_comment(event, UNAVAILABLE_APPROVAL_FILES_MESSAGE.format(unavailable_files=', '.join(wrong_files)))
            return

        file_names_with_content: list[tuple[str, str]] = get_particular_files_from_s3_directory(
            config.artifacts_bucket, path_to_files_for_approval, rest_comment
        )
    else:
        file_names_with_content = get_all_files_from_s3_directory(
            config.artifacts_bucket, path_to_files_for_approval
        )

    add_award_to_note(event, SUCCESS)

    if not file_names_with_content:
        logger.warning('No corrected files found in artifact s3 bucket')
        post_comment(event, NO_APPROVAL_FILES_MESSAGE)
        return

    repo_contents = get_files_content_from_repo(event, [file_name for file_name, _ in file_names_with_content])
    post_comment(event, render_diff_message(file_names_with_content, repo_contents))


def handle_bot_commands(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Route a parsed bot command to the appropriate handler.

    Args:
        event: Event payload carrying comment and request metadata.
        rest_comment: Comment tokens after the leading ``bot`` keyword.
    """
    logger.info('Processing bot commands...')
    logger.debug(f"Parsed command arguments: {rest_comment}.")
    if rest_comment:
        command: str = rest_comment[0]
        rest_comment: list[str] = rest_comment[1:]

        if command == 'approve' and rest_comment:
            logger.info('Approve context found in the comment.')
            handle_approve_command(event, rest_comment)

        elif command == 'list':
            logger.info('List context found in the comment.')
            add_award_to_note(event, SUCCESS)
            handle_list_command(event)

        elif command == 'prompt' and rest_comment:
            logger.info('Prompt context found in the comment.')
            add_award_to_note(event, SUCCESS)
            handle_prompt_command(event, rest_comment)

        elif command == 'show':
            logger.info('Show context found in the comment.')
            handle_show_command(event, rest_comment)

        elif command == 'diff':
            logger.info('Diff context found in the comment.')
            handle_diff_command(event, rest_comment)

        elif command == 'flush':
            logger.info('Flush context found in the comment.')
            handle_flush_command(event, rest_comment)
        else:
            logger.info(f'Unknown bot command: {command}')
            add_award_to_note(event, FAILURE)
    else:
        logger.info('No specific bot command provided.')
        add_award_to_note(event, FAILURE)


def handle_prompt_command(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Handle the ``prompt`` bot command.

    Args:
        event: Event payload used to load context and persist the AI response.
        rest_comment: Prompt tokens after the command keyword.
    """
    logger.info('Processing prompt command...')
    prompt = ' '.join(rest_comment)
    user_message = {'content': prompt, 'role': 'user'}
    messages_for_ai = get_context_memory_window(event) + [user_message]

    logger.debug(f"Messages prepared for sending to AI: {messages_for_ai}.")
    response = generate_response_ai(messages_for_ai)

    logger.info(f"Received AI response >\n{response}")

    event.setdefault("metadata", {}).update({"prompt": prompt, "ai_response": response["message"].strip()})

    ai_response_message_to_ui = AI_RESPONSE_MESSAGE.format(ai_response=response["message"],
                                                           total_tokens=response["tokens"]["total_tokens"],
                                                           prompt_tokens=response["tokens"]["prompt_tokens"],
                                                           completion_tokens=response["tokens"]["completion_tokens"])
    post_comment(event, ai_response_message_to_ui)
    handle_ai_response_message(event)
    create_context_memory_window(event)


def render_approval_commit_message(approved_files: list[str], include_suffix: bool = False) -> str:
    """Render a wrapped commit message for approved AI-generated files.

    Args:
        approved_files: Approved repository paths to include in the message.
        include_suffix: Whether to append ``and others`` to the message.

    Returns:
        A wrapped commit message that fits the repository's line-width limit.
    """
    commit_message_prefix = f"AI-bot fixed issues in {'the file' if len(approved_files) == 1 else 'files'}"
    commit_message_suffix = 'and others'
    message_parts = [commit_message_prefix]
    if approved_files:
        message_parts.append(', '.join(approved_files))
    if include_suffix:
        message_parts.append(commit_message_suffix)

    message = ' '.join(message_parts)
    return textwrap.fill(message, width=72, break_long_words=False, break_on_hyphens=False)


def build_approval_commit_message(approved_files: list[str]) -> str:
    """Build a commit message for approved AI-generated file changes.

    Args:
        approved_files: Approved repository paths to include in the message.

    Returns:
        A commit message trimmed to the repository length constraints.
    """
    commit_message = render_approval_commit_message(approved_files)

    if len(commit_message) <= 1000:
        return commit_message

    selected_files: list[str] = []
    for file_name in approved_files:
        candidate_files = selected_files + [file_name]
        candidate_message = render_approval_commit_message(candidate_files, include_suffix=True)
        if len(candidate_message) <= 1000:
            selected_files.append(file_name)
        else:
            break

    return render_approval_commit_message(selected_files, include_suffix=True)


def handle_approve_command(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Handle the ``approve`` bot command.

    Args:
        event: Event payload used to resolve artifacts and commit changes.
        rest_comment: File names or approval keywords supplied by the user.
    """
    logger.info('Processing approve command...')

    merge_or_pull_req_id = event.get('metadata', {}).get('merge_or_pull_req_id')
    path_to_files_for_approval = f"{config.path_to_artifacts}/{merge_or_pull_req_id}/"

    if rest_comment[0] in {'*', 'all'}:
        logger.info('Approving all corrected files...')

        file_names_with_content: list[tuple[str, str]] = get_all_files_from_s3_directory(
            config.artifacts_bucket, path_to_files_for_approval
        )

        logger.debug(f"Corrected files from S3 artifacts with its content: {file_names_with_content}")

        if file_names_with_content:
            logger.info('Committing all approved corrected files...')

            files_to_check: list[str] = [file_key for file_key, _ in file_names_with_content]

            if not check_files_exist_in_repo(event, files_to_check):
                logger.warning('Some approved files do not exist in the repository.')
                add_award_to_note(event, FAILURE)
                post_comment(
                    event,
                    FILES_NOT_IN_REPO_MESSAGE.format(files=', '.join(files_to_check))
                )
                return

            commit_message = build_approval_commit_message(files_to_check)
            commit_files_to_branch(event, file_names_with_content, commit_message)
            delete_files_from_s3(config.artifacts_bucket, path_to_files_for_approval)
            add_award_to_note(event, SUCCESS)

        else:
            logger.warning('No corrected files are available for approval.')
            add_award_to_note(event, FAILURE)
            post_comment(event, NO_APPROVAL_FILES_MESSAGE)
    else:
        logger.info('Approving specific rest_comment...')

        fixed_files: list[str] = get_file_names_from_s3_directory(config.artifacts_bucket, path_to_files_for_approval)

        wrong_files = [file_name for file_name in rest_comment if file_name not in fixed_files]
        if wrong_files:
            logger.warning(f'Requested files are not available for approval: {wrong_files}.')
            unavailable_files = ', '.join(wrong_files)
            add_award_to_note(event, FAILURE)
            post_comment(
                event,
                UNAVAILABLE_APPROVAL_FILES_MESSAGE.format(unavailable_files=unavailable_files)
            )
        else:
            if not check_files_exist_in_repo(event, rest_comment):
                logger.warning('Some selected files do not exist in the repository.')
                add_award_to_note(event, FAILURE)
                selected_files = ', '.join(rest_comment)
                post_comment(
                    event,
                    FILES_NOT_IN_REPO_MESSAGE.format(files=selected_files)
                )
                return

            files_names_with_content: list[tuple[str, str]] = get_particular_files_from_s3_directory(
                config.artifacts_bucket, path_to_files_for_approval, rest_comment
            )

            commit_message = build_approval_commit_message(rest_comment)
            commit_files_to_branch(event, files_names_with_content, commit_message)
            delete_files_from_s3(config.artifacts_bucket, path_to_files_for_approval)
            add_award_to_note(event, SUCCESS)

def handle_flush_command(event: dict[str, Any], rest_comment: list[str]) -> None:
    """Handle the ``flush`` bot command.

    Args:
        event: Event payload used to delete artifacts.
        rest_comment: File names.
    """
    logger.info('Processing flush command...')

    merge_or_pull_req_id = event.get('metadata', {}).get('merge_or_pull_req_id')
    path_to_files_for_deletion = f"{config.path_to_artifacts}/{merge_or_pull_req_id}/"

    file_names = rest_comment

    if len(rest_comment) == 1 and rest_comment[0] in ('*', 'all') or not rest_comment:
        file_names = None

    files_in_path = get_file_names_from_s3_directory(config.artifacts_bucket, path_to_files_for_deletion)
    if file_names:
        absent_files = [file_name for file_name in file_names if not file_name in files_in_path]
        if absent_files:
            logger.warning(f"Files requested for deletion are not available in s3 bucket: {absent_files}")
            add_award_to_note(event, FAILURE)
            post_comment(event, UNAVAILABLE_DELETION_FILES_MESSAGE.format(unavailable_files=', '.join(absent_files)))
            return

    if not files_in_path:
        logger.warning('No corrected files found in artifact s3 bucket')
        add_award_to_note(event, SUCCESS)
        post_comment(event, NO_DELETION_FILES_MESSAGE)
        return


    try:
        delete_response = delete_files_from_s3(config.artifacts_bucket, path_to_files_for_deletion, file_names)

    except CommonException as e:
        logger.exception(f"An error occurred while trying to delete files from S3. Error: {e}")
        add_award_to_note(event, FAILURE)
        post_comment(event, DELETION_FILES_FAILURE_MESSAGE)
        return


    add_award_to_note(event, SUCCESS)

    deleted = delete_response.get("Deleted", [])

    deleted_files_str = '\n\n'.join(f'`{file_data["Key"].removeprefix(path_to_files_for_deletion)}`' for file_data in deleted)
    post_comment(event, FLUSH_FILES_MESSAGE.format(deleted_file_len=len(deleted),
                                                   deleted_files_str=deleted_files_str))
