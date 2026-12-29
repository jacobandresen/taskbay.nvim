(local T ((require :lib) {:name :keys}))
(local core (require :taskbay.core))
(local tasks (require :taskbay.store))
(local terminal (require :taskbay.terminal))
(local ui (require :taskbay.ui))

;; #44: contextual keys may remove only mappings Taskbay installed and still owns.
(T.issue 44
  (fn []
    (T.configure {:keys {:task :<F8> :send :<F10>}})
    (local keys (. ((. (require :taskbay.core) :settings)) :keys))
    (var active false)
    (rawset terminal :available #active)

    (fn mapped [key ?mode] (vim.fn.maparg key (or ?mode :n) false true))
    (fn unmapped? [key ?mode] (= nil (next (mapped key ?mode))))

    (fn refresh [available]
      (set active available)
      (set vim.b.taskbay_task (if available {:target {}}))
      (T.refresh_maps))

    (fn clear []
      (each [_ key (ipairs [keys.task keys.send])]
        (each [_ mode (ipairs [:n :x])] (pcall vim.keymap.del mode key))))

    (T.case "existing user mappings survive setup and refresh"
      (fn []
        (fn user [])
        (vim.keymap.set :n keys.task :<Nop>)
        (vim.keymap.set :n keys.send user)
        (vim.keymap.set :x keys.send :<Nop>)
        ((. (require :taskbay.ui) :setup))
        (refresh false)
        (assert (= :<Nop> (. (mapped keys.task) :rhs)))
        (assert (= user (. (mapped keys.send) :callback)))
        (assert (= :<Nop> (. (mapped keys.send :x) :rhs)))
        (refresh true)
        (assert (and (= :<Nop> (. (mapped keys.task) :rhs)) (= user (. (mapped keys.send) :callback))))
        (refresh false)
        (assert (and (= user (. (mapped keys.send) :callback))
                     (= :<Nop> (. (mapped keys.send :x) :rhs))))
        (clear)))

    (T.case "Taskbay mappings disappear when their actions are unavailable"
      (fn []
        (refresh true)
        (each [_ key (ipairs [keys.task keys.send])] (assert (. (mapped key) :callback)))
        (assert (. (mapped keys.send :x) :callback))
        (refresh false)
        (each [_ key (ipairs [keys.task keys.send])] (assert (unmapped? key)))
        (assert (unmapped? keys.send :x))))

    (T.case "user replacements of installed mappings survive"
      (fn []
        (refresh true)
        (fn replacement [])
        (vim.keymap.set :n keys.send replacement)
        (vim.keymap.set :x keys.send :<Nop>)
        (refresh false)
        (assert (= replacement (. (mapped keys.send) :callback)))
        (assert (= :<Nop> (. (mapped keys.send :x) :rhs)))
        (assert (unmapped? keys.task))
        (clear)))

    (T.case "buffer-local shadows are not mistaken for owned global mappings"
      (fn []
        (refresh true)
        (local owned (. (mapped keys.send) :callback))
        (vim.keymap.set :n keys.send owned {:buffer 0})
        (refresh false)
        (let [shadow (mapped keys.send)]
          (assert (and (= 1 shadow.buffer) (= owned shadow.callback))))
        (let [global-map (accumulate [found nil _ map (ipairs (vim.api.nvim_get_keymap :n))]
                           (if (= keys.send map.lhs) map found))]
          (assert (and global-map (= owned global-map.callback))
                  "A buffer-local shadow must not delete the global mapping"))
        (vim.keymap.del :n keys.send {:buffer 0})
        (refresh false)
        (assert (unmapped? keys.send)
                "The owned global mapping is removed once it is visible again")))))

;; Stopping a task's agent from its tab: Space a x and :TaskbayStop, without the panel.
(T.issue 84
  (fn []
    (local repository (T.create_repository :repo))
    (vim.api.nvim_set_current_dir repository.root)
    (ui.setup)
    (local key (. (core.settings) :keys :stop))

    (fn last-message-has? [text] (: (. T.messages (length T.messages)) :find text 1 true))
    (fn mapped? [] (not= nil (next (vim.fn.maparg key :n false true))))
    (fn float? [] (not= "" (. (vim.api.nvim_win_get_config 0) :relative)))

    (fn prepare [title]
      (let [task (tasks.create repository title)]
        (T.await #(core.prepare repository task :main true))))

    (fn tab-open? [workspace]
      (accumulate [open false _ tab (ipairs (vim.api.nvim_list_tabpages)) &until open]
        (= workspace.id (. vim.t tab :taskbay_workspace))))

    (T.case "the stop key exists only while the current task's agent runs, and stops it"
      (fn []
        (T.refresh_maps)
        (assert (not (mapped?)) "No task tab: no stop key")
        (let [workspace (prepare "Stop from the tab")]
          (core.open workspace)
          (T.refresh_maps)
          (assert (not (mapped?)) "A prepared task without an agent has nothing to stop")
          (let [job (T.start workspace)]
            (T.refresh_maps)
            (assert (mapped?) "A running agent maps the stop key")
            (vim.fn.feedkeys (vim.keycode key) :xt)
            (assert (vim.wait 5000 #job.exited 10) "The stop key stops the agent"))
          (assert (= :stopped (core.status workspace))
                  (.. "Stopped by request, not an error: " (core.status workspace)))
          (assert (vim.wait 5000 #(not (tab-open? workspace)) 10) "Stopping closes the task's tab")
          (assert (last-message-has? "closed its tab") (T.said))
          (T.refresh_maps)
          (assert (not (mapped?)) "The stop key disappears once the agent has stopped")
          (core.open workspace)
          (let [job (T.start workspace)]
            (vim.cmd.TaskbayStop)
            (assert (vim.wait 5000 #(and job.exited (not (tab-open? workspace))) 10)
                    ":TaskbayStop stops the agent and closes its tab")))))

    (T.case "stopping a task whose agent is still starting cancels the start"
      (fn []
        (let [workspace (prepare "Stop while starting")]
          (var done false)
          (core.task (fn []
                       (core.start workspace)
                       (set done true)))
          (assert (core.stop_task workspace) "A starting agent can be stopped")
          (assert (and (vim.wait 5000 #done 10) (not (. core.jobs workspace.id)))
                  "No agent after the stop")
          (T.await #(core.stop_wait workspace (T.start workspace))))))

    (T.case "stopping a task that restarts leaves it without an agent"
      (fn []
        (let [workspace (prepare "Stop while restarting")
              job (T.start workspace)]
          (var done false)
          (T.choose [{:match :Restart :answer "Restart with the current task"}])
          (core.task (fn []
                       (core.restart workspace)
                       (set done true)))
          (assert (vim.wait 5000 #job.exited 1))
          (assert (core.stop_task workspace) "A restarting agent can be stopped")
          (assert (and (vim.wait 5000 #done 10) (not (core.live_job workspace)))))))

    (T.case "x in a panel opened over the task's own tab closes the tab and reopens the panel"
      (fn []
        (let [workspace (prepare "Stop from the panel")
              _ (core.open workspace)
              job (T.start workspace)]
          (vim.cmd.stopinsert)
          (ui.dashboard workspace.id)
          (assert (vim.wait 3000 #(and (not= "" vim.bo.filetype) (float?)) 10) "Panel open")
          (vim.fn.feedkeys :x :xt)
          (assert (vim.wait 5000 #job.exited 10) "x stops the agent")
          (assert (vim.wait 3000 #(not (tab-open? workspace)) 10)
                  (.. "The task's tab is closed: " (T.said)))
          (assert (vim.wait 3000 float? 10) "The panel is open again where the user landed")
          (vim.cmd.close))))

    (T.case ":TaskbayStop outside a task tab only explains"
      (fn []
        (vim.cmd.tabnew)
        (vim.cmd.TaskbayStop)
        (assert (last-message-has? "Not in a task tab") (T.said))
        (vim.cmd.tabclose)))))

(T.done "regressions: keys (#44, #84)")
