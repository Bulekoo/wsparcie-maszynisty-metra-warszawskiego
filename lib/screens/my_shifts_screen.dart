import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/repositories/shift_repository.dart';
import '../models/shift.dart';
import '../providers/auth_provider.dart';
import 'shift_report_screen.dart';

class MyShiftsScreen extends StatefulWidget {
  const MyShiftsScreen({super.key});

  @override
  State<MyShiftsScreen> createState() => _MyShiftsScreenState();
}

class _MyShiftsScreenState extends State<MyShiftsScreen> {
  final _repository = ShiftRepository();
  List<Shift>? _shifts;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final uid = context.read<AuthProvider>().appUser!.uid;
    try {
      final shifts = await _repository.getShiftsForUser(uid);
      if (!mounted) return;
      setState(() => _shifts = shifts);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Nie udało się pobrać listy zmian');
    }
  }

  @override
  Widget build(BuildContext context) {
    final shifts = _shifts;
    return Scaffold(
      appBar: AppBar(title: const Text('Moje zmiany')),
      body: _error != null
          ? Center(child: Text(_error!))
          : shifts == null
              ? const Center(child: CircularProgressIndicator())
              : shifts.isEmpty
                  ? const Center(child: Text('Brak zakończonych ani trwających zmian.'))
                  : ListView.builder(
                      itemCount: shifts.length,
                      itemBuilder: (context, index) {
                        final shift = shifts[index];
                        return ListTile(
                          leading: Icon(
                            shift.status == ShiftStatus.active ? Icons.play_circle : Icons.check_circle,
                            color: shift.status == ShiftStatus.active ? Colors.green : Colors.grey,
                          ),
                          title: Text('Linia ${shift.lineName}'
                              '${shift.obiegNumber != null ? ' · Obieg ${shift.obiegNumber}' : ''}'),
                          subtitle: Text(DateFormat('dd.MM.yyyy HH:mm').format(shift.startedAt)),
                          trailing: Text('${shift.departures.length} odjazdów'),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => ShiftReportScreen(shift: shift)),
                          ),
                        );
                      },
                    ),
    );
  }
}
