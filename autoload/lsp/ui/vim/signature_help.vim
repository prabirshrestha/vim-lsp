" vint: -ProhibitUnusedVariable
let s:debounce_timer_id = 0

" Keeps track of the last signature help and last signature generation per server
let s:last_signature_help = {}
let s:last_signature_generation = {}

function! s:not_supported(what) abort
    return lsp#utils#error(a:what.' not supported for '.&filetype)
endfunction

function! lsp#ui#vim#signature_help#get_signature_help_under_cursor() abort
    let l:servers = filter(lsp#get_allowed_servers(), 'lsp#capabilities#has_signature_help_provider(v:val)')

    if len(l:servers) == 0
        call s:not_supported('Retrieving signature help')
        return
    endif

    let l:text_document = lsp#get_text_document_identifier()
    let l:uri = l:text_document['uri']
    let l:position = lsp#get_position()

    for l:server in l:servers
        let l:signature_entry = get(s:last_signature_help, l:server, {})
        let l:signature_generation = get(s:last_signature_generation, l:server, 0)

        if l:uri !=# get(l:signature_entry, 'uri', '')
                    \ || l:position !=# get(l:signature_entry, 'position', {})
                    \ || l:signature_generation !=# get(l:signature_entry, 'generation', -1)
            let l:signature_generation += 1
            let s:last_signature_generation[l:server] = l:signature_generation
        endif
        call lsp#send_request(l:server, {
            \ 'method': 'textDocument/signatureHelp',
            \ 'params': {
            \   'textDocument': l:text_document,
            \   'position': l:position,
            \ },
            \ 'on_notification': function('s:handle_signature_help', [l:server, l:signature_generation]),
            \ })
    endfor

    call lsp#log('Retrieving signature help')
    return
endfunction

function! s:handle_signature_help(server, generation, data) abort
    let l:current_entry = get(s:last_signature_help, a:server, {})
    let l:current_generation = get(s:last_signature_generation, a:server, 0)

    " Ignore responses to requests made from an older cursor context.
    if a:generation < l:current_generation
        return
    endif

    if lsp#client#is_error(a:data['response'])
        call lsp#utils#error('Failed to retrieve signature help information for ' . a:server)
        return
    endif

    if !has_key(a:data['response'], 'result')
        return
    endif

    if !empty(a:data['response']['result']) && !empty(a:data['response']['result']['signatures'])
        " Get current signature.
        let l:signatures = get(a:data['response']['result'], 'signatures', [])
        let l:signature_index = get(a:data['response']['result'], 'activeSignature', 0)
        let l:signature_position = get(a:data['request']['params'], 'position', {})
        let l:signature_uri = get(get(a:data['request']['params'], 'textDocument', {}), 'uri', '')

        " Compare the newly received signatures against the cached (if any)
        if !empty(l:current_entry)
            let l:current_uri = l:current_entry['uri']
            let l:current_signatures = l:current_entry['signatures']
            let l:current_signature_index = l:current_entry['signature_index']

            let l:is_same_signature = l:current_signatures ==# l:signatures
            let l:is_same_uri = l:current_uri ==# l:signature_uri
            let l:is_same_position = l:current_entry['position'] ==# l:signature_position

            " If this is still the same signature, try to advance to the next
            " overload by incrementing the previously active signature index.
            if l:is_same_uri && l:is_same_position && l:is_same_signature
                let l:signature_index = l:current_signature_index + 1
                if l:signature_index >= len(l:signatures)
                    let l:signature_index = 0
                endif
            endif
        endif

        let l:signature = get(l:signatures, l:signature_index, {})
        if empty(l:signature)
            return
        endif

        " Cache the last signature
        let s:last_signature_help[a:server] = {
            \ 'signatures': l:signatures,
            \ 'signature_index': l:signature_index,
            \ 'uri': l:signature_uri,
            \ 'position': l:signature_position,
            \ 'generation': a:generation,
            \ }

        " Signature label.
        let l:label = l:signature['label']

        " Mark current parameter.
        let l:result = a:data['response']['result']
        let l:parameters = get(l:signature, 'parameters', [])
        if !empty(l:parameters) && (has_key(l:signature, 'activeParameter') || has_key(l:result, 'activeParameter'))
            let l:parameter_index = get(l:signature, 'activeParameter', get(l:result, 'activeParameter', 0))
            if l:parameter_index < 0
                let l:parameter_index = 0
            endif
            if l:parameter_index >= len(l:parameters)
                let l:parameter_index = len(l:parameters) - 1
            endif
            let l:parameter = l:parameters[l:parameter_index]
            let l:parameter_label = s:get_parameter_label(l:signature, l:parameter)
            if !empty(l:parameter_label)
                let l:label = substitute(l:label, '\V\(' . escape(l:parameter_label, '\/?') . '\)', '`\1`', 'g')
            endif
        endif

        let l:contents = [l:label]

        if exists('l:parameter')
            let l:parameter_doc = s:get_parameter_doc(l:parameter)
            if !empty(l:parameter_doc)
                call add(l:contents, '')
                call add(l:contents, l:parameter_doc)
                call add(l:contents, '')
            endif
        endif

        if has_key(l:signature, 'documentation')
            call add(l:contents, l:signature['documentation'])
        endif

        call lsp#ui#vim#output#preview(a:server, l:contents, {'statusline': ' LSP SignatureHelp'})
        return
    else
        " signature help is used while inserting. So this must be graceful.
        "call lsp#utils#error('No signature help information found')
    endif
endfunction

function! s:get_parameter_label(signature, parameter) abort
    if has_key(a:parameter, 'label')
        if type(a:parameter['label']) == type([])
            let l:string_range = a:parameter['label']
            return strcharpart(
                        \ a:signature['label'],
                        \ l:string_range[0],
                        \ l:string_range[1] - l:string_range[0])
        endif
        return a:parameter['label']
    endif
    return ''
endfunction

function! s:get_parameter_doc(parameter) abort
    if !has_key(a:parameter, 'documentation')
        return ''
    endif

    let l:doc = copy(a:parameter['documentation'])
    if type(l:doc) == type({})
        let l:doc['value'] = printf('***%s*** - %s', a:parameter['label'], l:doc['value'])
        return l:doc
    endif
    return printf('***%s*** - %s', a:parameter['label'], l:doc)
endfunction

function! s:on_cursor_moved() abort
    let l:bufnr = bufnr('%')
    call timer_stop(s:debounce_timer_id)
    if g:lsp_signature_help_enabled
        let s:debounce_timer_id = timer_start(g:lsp_signature_help_delay, function('s:on_text_changed_after', [l:bufnr]), { 'repeat': 1 })
    endif
endfunction

function! s:on_text_changed_after(bufnr, timer) abort
    if bufnr('%') != a:bufnr
        return
    endif
    if index(['i', 's'], mode()[0]) == -1
        return
    endif
    if win_id2win(lsp#ui#vim#output#getpreviewwinid()) >= 1
        return
    endif

    " Cache trigger chars since this loop is heavy
    let l:chars = get(b:, 'lsp_signature_help_trigger_character', [])
    if empty(l:chars)
        for l:server_name in lsp#get_allowed_servers(a:bufnr)
            let l:chars += lsp#capabilities#get_signature_help_trigger_characters(l:server_name)
        endfor
        let b:lsp_signature_help_trigger_character = l:chars
    endif

    if index(l:chars, lsp#utils#_get_before_char_skip_white()) >= 0
        call lsp#ui#vim#signature_help#get_signature_help_under_cursor()
    endif
endfunction

function! lsp#ui#vim#signature_help#setup() abort
    augroup _lsp_signature_help_
        autocmd!
        autocmd CursorMoved,CursorMovedI * call s:on_cursor_moved()
    augroup END
endfunction

function! lsp#ui#vim#signature_help#_disable() abort
    augroup _lsp_signature_help_
        autocmd!
    augroup END
endfunction

