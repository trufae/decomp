// Small independent fixture: the loader reads this binary, never executes it.
struct Base {
    virtual ~Base() {}
    virtual int value() const { return 3; }
};
struct Derived : Base {
    int value() const override { return 7; }
};
int main(int argc, char**) {
    Base* p = argc > 1 ? new Base : new Derived;
    int result = p->value();
    delete p;
    return result;
}
