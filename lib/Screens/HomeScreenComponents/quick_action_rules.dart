// prod test (19 Oct): Home › Quick actions shown for the company's modules (pure, tested).
class QuickActionRules {
  QuickActionRules._();

  /// The quick actions, in order. Tasks only when the Task Manager module is on (WfTasks.enabled).
  static List<String> visible({required bool tasks}) => [
        'leave',
        if (tasks) 'tasks',
        'break',
        'schedule',
      ];
}
